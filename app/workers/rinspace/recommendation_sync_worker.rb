# frozen_string_literal: true

class Rinspace::RecommendationSyncWorker
  include Sidekiq::Worker

  sidekiq_options retry: 8

  def perform(status_id)
    status = Status.includes(:account, :tags).find_by(id: status_id)
    eligible = status&.local? && status&.public_visibility? && !status.discarded? && status.rinspace_review_state == 'approved' && status.account.discoverable? && !status.account.unavailable? && !status.reblog? && status.account.user&.approved? && status.account.user&.confirmed?
    Rinspace::GorseClient.new.upsert_status(status_id:, hidden: !eligible, timestamp: status&.created_at, labels: labels(status, eligible))
  rescue Rinspace::GorseClient::UnavailableError => error
    raise error if ENV['RINSPACE_LOCAL_ONLY'] == 'true'
  end
  private

  def labels(status, eligible)
    return {} unless eligible

    topics = RinspaceTagBinding.where(tag_id: status.tags.map(&:id), state: 'verified').pluck(:rinspace_tag_id).map { |id| "tag:#{id}" }
    { world: 'inner', type: 'mastodon-status', topics:, authorId: RinspaceIdentityBinding.find_by(account_id: status.account_id, state: 'verified')&.subject || "mastodon-account:#{status.account_id}" }
  end
end
