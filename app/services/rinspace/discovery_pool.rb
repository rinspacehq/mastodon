# frozen_string_literal: true

require 'digest'

class Rinspace::DiscoveryPool
  LIMIT = 400

  def self.scope
    Status.kept.local.where(visibility: :public, rinspace_review_state: 'approved', reblog_of_id: nil)
      .joins(:account).merge(Account.searchable).where(accounts: { suspended_at: nil, silenced_at: nil, discoverable: true, memorial: false, moved_to_account_id: nil })
  end

  def ids(account: nil, subject: nil, personalized: false)
    ranked = []
    ranked = Rinspace::GorseClient.new.recommend(user_id: subject, limit: LIMIT, offset: 0) if personalized && subject.present?
    recent_activity_ids = Favourite.where(created_at: 7.days.ago..).order(created_at: :desc).limit(LIMIT).pluck(:status_id)
    candidates = (ranked + self.class.scope.order(id: :desc).limit(LIMIT).pluck(:id) + recent_activity_ids).uniq.first(LIMIT * 2)
    statuses = self.class.scope.where(id: candidates).includes(:tags).to_a
    metrics = recent_metrics(statuses.map(&:id))
    interests = personalized && account ? TagFollow.where(account_id: account.id).limit(100).pluck(:tag_id) : []
    explicit_interests = if personalized && account&.user
                           JSON.parse(account.user.settings['rinspace.recommendation_interests_json']).map(&:downcase)
                         else
                           []
                         end
    ranks = ranked.each_with_index.to_h
    rows = statuses.map do |status|
      metric = metrics.fetch(status.id, {})
      normalized = status.text.to_s.gsub(/\s+/, ' ').strip
      {
        id: status.id, author_id: status.account_id, created_at: status.created_at,
        activity_at: metric.fetch(:activity_at, status.created_at),
        engagement: metric.fetch(:engagement, 0),
        affinity: ((ranks.key?(status.id) ? 0.15 / (1 + ranks[status.id] / 20.0) : 0) + ((status.tags.map(&:id) & interests).any? || (status.tags.map { |t| t.name.downcase } & explicit_interests).any? ? 0.2 : 0)),
        fingerprint: normalized.length >= 80 ? Digest::SHA256.hexdigest(normalized) : nil,
      }
    end
    Rinspace::DiscoveryRanker.new.call(rows)
  rescue Rinspace::GorseClient::UnavailableError
    ids(account:, personalized: false)
  end

  private

  def recent_metrics(ids)
    return {} if ids.empty?

    # Unique people, not retries, self-likes, impressions or private replies.
    sql = <<~SQL.squish
      SELECT status_id, COUNT(DISTINCT actor_id) AS engagement, MAX(created_at) AS activity_at
      FROM (
        SELECT f.status_id, f.account_id AS actor_id, f.created_at
        FROM favourites f JOIN statuses s ON s.id=f.status_id JOIN accounts actor ON actor.id=f.account_id
        WHERE f.status_id IN (:ids) AND f.account_id<>s.account_id AND f.created_at>=:since AND actor.suspended_at IS NULL AND actor.silenced_at IS NULL
        UNION ALL
        SELECT s.in_reply_to_id, s.account_id, s.created_at
        FROM statuses s JOIN statuses parent ON parent.id=s.in_reply_to_id
        WHERE s.in_reply_to_id IN (:ids) AND s.account_id<>parent.account_id
          AND s.visibility=0 AND s.deleted_at IS NULL AND s.rinspace_review_state='approved' AND s.created_at>=:since
      ) activity GROUP BY status_id
    SQL
    Status.connection.select_all(Status.sanitize_sql_array([sql, { ids:, since: 7.days.ago }])).to_h do |row|
      [row['status_id'].to_i, { engagement: row['engagement'].to_i, activity_at: Time.parse(row['activity_at'].to_s) }]
    end
  end
end
