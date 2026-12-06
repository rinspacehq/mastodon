# frozen_string_literal: true

# Minimal authorization projection, authenticated by the existing service HMAC.
class Api::Rinspace::V1::DiscoveryController < Api::Rinspace::V1::BaseController
  def create
    subjects = Array(params.require(:subjects)).map(&:to_s).uniq
    return render(json: { error: 'too_many_subjects' }, status: :unprocessable_content) if subjects.size > 500

    viewer = RinspaceIdentityBinding.find_by(subject: params.require(:subject), state: 'verified')&.account
    bindings = RinspaceIdentityBinding.where(subject: subjects).includes(:account).to_a
    accounts = Account.local.where(id: bindings.select { |b| b.state == 'verified' }.map(&:account_id)).searchable.where(discoverable: true).without_silenced.without_memorial
    accounts = accounts.not_excluded_by_account(viewer).not_domain_blocked_by_account(viewer) if viewer
    allowed_ids = accounts.pluck(:id).to_set
    excluded = bindings.filter_map { |b| b.subject unless allowed_ids.include?(b.account_id) }
    suggestions = viewer ? AccountSuggestions::RinspaceSource.new.eligible_ids(viewer, allowed_ids.to_a).to_set : allowed_ids
    excluded_users = bindings.filter_map { |b| b.subject unless suggestions.include?(b.account_id) }
    render json: {
      personalized: !!viewer&.user&.settings&.[]('rinspace.personalized_recommendations'),
      excludedSubjects: excluded,
      excludedUsers: excluded_users,
    }
  end
end
