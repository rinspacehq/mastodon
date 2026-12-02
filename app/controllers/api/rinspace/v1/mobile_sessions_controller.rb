# frozen_string_literal: true

class Api::Rinspace::V1::MobileSessionsController < Api::Rinspace::V1::BaseController
  skip_before_action :authenticate_control_plane!
  before_action :authenticate_app_bridge!

  SCOPES = %w[
    read:accounts read:statuses read:bookmarks read:notifications read:follows read:search
    write:statuses write:media write:favourites write:bookmarks write:follows write:mutes write:reports
  ].freeze

  def create
    response.headers['Cache-Control'] = 'private, no-store'
    uid, sid = params.values_at(:uid, :sid)
    version = Integer(params[:version], exception: false)
    auth_time = Integer(params[:auth_time], exception: false)
    issuer = ENV.fetch('OIDC_ISSUER', '').delete_suffix('/')
    unless uid.is_a?(String) && uid.bytesize.between?(1, 512) &&
           sid.is_a?(String) && Rinspace::ParentSessionClient::UUID_PATTERN.match?(sid) &&
           version&.positive? && auth_time&.positive? && auth_time <= Time.current.to_i && issuer.present?
      return render json: { error: 'invalid_request' }, status: :bad_request
    end

    application = Doorkeeper::Application.by_uid_and_secret(params[:client_id], params[:client_secret])
    unless application&.confidential? && application.name == 'Rinspace App' &&
           application.redirect_uri == 'com.rinspace.app://oauth' && application.scopes.to_a.sort == SCOPES.sort
      raise Mastodon::NotPermittedError
    end

    user = RinspaceIdentityBinding.find_by(subject: uid, state: 'verified')&.account&.user
    raise Mastodon::NotPermittedError unless user&.functional?

    Rinspace::ParentSessionClient.new.assert_active!(issuer:, uid:, sid:, version:, runtime: 'mastodon-api')
    token = user.with_lock do
      previous = Doorkeeper::AccessToken.where(application_id: application.id, resource_owner_id: user.id,
                                              rinspace_parent_issuer: issuer, rinspace_parent_sid: sid, revoked_at: nil)
      previous.each(&:revoke)
      Doorkeeper::AccessToken.create!(
        application:, resource_owner_id: user.id, scopes: SCOPES.join(' '),
        rinspace_parent_issuer: issuer, rinspace_parent_uid: uid, rinspace_parent_sid: sid,
        rinspace_parent_version: version, rinspace_parent_auth_time: Time.zone.at(auth_time)
      )
    end
    render json: { access_token: token.plaintext_token }
  rescue Rinspace::ParentSessionClient::InactiveError
    render json: { error: 'unauthorized' }, status: :unauthorized
  rescue Rinspace::ParentSessionClient::UnavailableError
    render json: { error: 'identity_unavailable' }, status: :service_unavailable
  end

  private

  def authenticate_app_bridge!
    raise Mastodon::NotPermittedError unless Rinspace::ServiceRequest.verify!(request) == 'rinspace'
  end
end
