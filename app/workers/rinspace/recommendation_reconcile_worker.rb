# frozen_string_literal: true

class Rinspace::RecommendationReconcileWorker
  include Sidekiq::Worker

  sidekiq_options retry: 3, queue: 'scheduler'

  def perform(after_id = 0)
    return unless Mastodon::RinspaceLocalOnly.enabled?

    # Repair lost callbacks and account discoverability in sequential batches.
    statuses = Status.with_discarded.local.where(id: (after_id.to_i + 1)..).reorder(:id).limit(100).includes(:account, :tags)
    statuses.each { |status| Rinspace::RecommendationSyncWorker.new.perform(status.id) }
    ids = statuses.map(&:id)
    Favourite.where(status_id: ids).find_each { |f| Rinspace::RecommendationFeedbackWorker.new.perform('like', f.account_id, f.status_id) }
    Bookmark.where(status_id: ids).find_each { |b| Rinspace::RecommendationFeedbackWorker.new.perform('bookmark', b.account_id, b.status_id) }
    Status.kept.local.where(in_reply_to_id: ids, visibility: :public, rinspace_review_state: 'approved').find_each { |s| Rinspace::RecommendationFeedbackWorker.new.perform('reply', s.account_id, s.in_reply_to_id) }
    Status.kept.local.where(reblog_of_id: ids, visibility: :public, rinspace_review_state: 'approved').find_each { |s| Rinspace::RecommendationFeedbackWorker.new.perform('repost', s.account_id, s.reblog_of_id) }
    self.class.perform_in(2.seconds, statuses.last.id) if statuses.size == 100
  end
end
