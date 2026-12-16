# frozen_string_literal: true

class Api::Rinspace::V1::IdentityBindingsController < Api::Rinspace::V1::BaseController
  def create
    permitted = identity_params
    result = Rinspace::EnsureIdentityService.new.call(
      expected_account_id: permitted[:expectedAccountId],
      subject: permitted[:subject], handle: permitted[:handle], display_name: permitted[:displayName],
      avatar_url: permitted.key?(:avatarUrl) ? permitted[:avatarUrl] : nil,
      header_url: permitted.key?(:headerUrl) ? permitted[:headerUrl] : nil,
      bio: permitted[:bio] || '', version: permitted[:version],
      state: permitted[:state] || 'active'
    )
    render json: { accountId: result.account.id, handle: result.account.username, version: result.version }
  rescue Rinspace::EnsureIdentityService::MediaUnavailable
    render json: { error: 'profile_media_unavailable' }, status: :bad_gateway
  rescue ArgumentError
    render json: { error: 'invalid_request' }, status: :unprocessable_content
  end

  private

  def identity_params
    params.permit(:expectedAccountId, :subject, :handle, :displayName, :avatarUrl, :headerUrl, :bio, :version, :state)
  end
end
