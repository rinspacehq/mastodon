# frozen_string_literal: true

class Rinspace::RecommendationService
  SNAPSHOT_TTL = 10.minutes

  def call(account:, subject:, limit:, max_id: nil, personalized: true, offset: 0)
    limit = limit.to_i.clamp(1, 40)
    personalized = false unless account && subject.present?
    key = "rinspace/discovery/#{Rinspace::DiscoveryRanker::VERSION}/#{account&.id || 'public'}/#{personalized}"
    ids = Rails.cache.fetch(key, expires_in: SNAPSHOT_TTL) do
      Rinspace::DiscoveryPool.new.ids(account:, subject:, personalized:)
    end
    # A ranked cursor is an anchor in this sequence, never a numeric ID range.
    start = max_id.present? ? ids.index(max_id.to_i)&.+(1) : [offset.to_i, 0].max
    return [] unless start

    page_ids = ids.drop(start)
    # Permissions remain live while the ID-only ordering snapshot is cached.
    allowed = Rinspace::DiscoveryPool.scope.where(id: page_ids).pluck(:id).to_set
    statuses = Status.permitted_statuses_from_ids(page_ids, account, stable: true)
    statuses.select { |status| allowed.include?(status.id) }.first(limit)
  end
end
