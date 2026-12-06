# frozen_string_literal: true

class Rinspace::RecommendationFeedbackWorker
  include Sidekiq::Worker

  sidekiq_options retry: 5

  ALLOWED_TYPES = %w[like repost reply bookmark follow read].freeze

  def perform(feedback_type, account_id, status_id = nil, active = true, target_account_id = nil)
    return unless ALLOWED_TYPES.include?(feedback_type)

    account = Account.local.find_by(id: account_id)
    user = account&.user
    binding = RinspaceIdentityBinding.find_by(account_id:, state: 'verified')
    return unless user && binding && !account.unavailable? && user.approved? && user.confirmed? && user.settings['rinspace.personalized_recommendations']

    # Following is an author relation, not a fabricated vote on their latest post.
    return if feedback_type == 'follow'

    status = Status.includes(:account).find_by(id: status_id)
    return unless status&.local? && status.public_visibility? && !status.discarded? && status.rinspace_review_state == 'approved' && status.account.discoverable? && !status.account.unavailable?
    return if active && status.account_id == account_id.to_i

    fact = case feedback_type
           when 'like' then Favourite.find_by(account_id:, status_id: status.id)
           when 'bookmark' then Bookmark.find_by(account_id:, status_id: status.id)
           when 'reply' then Status.kept.local.where(account_id:, in_reply_to_id: status.id, visibility: :public, rinspace_review_state: 'approved').order(:id).first
           when 'repost' then Status.kept.local.where(account_id:, reblog_of_id: status.id, visibility: :public, rinspace_review_state: 'approved').order(:id).first
           end
    active = fact.present? unless feedback_type == 'read'
    client = Rinspace::GorseClient.new
    if active
      client.feedback(subject: binding.subject, status_id: status.id, feedback_type:, timestamp: fact&.created_at || Time.now.utc)
    else
      client.delete_feedback(subject: binding.subject, status_id: status.id, feedback_type:)
    end
  rescue Rinspace::GorseClient::UnavailableError
    raise if ENV['RINSPACE_LOCAL_ONLY'] == 'true'
  end
end
