# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Rinspace mobile session bridge' do
  let(:path) { '/api/rinspace/v1/mobile_session' }
  let(:issuer) { 'https://rinspace.example/rinspace/auth' }
  let(:key) { 'a' * 32 }
  let(:user) { Fabricate(:user) }
  let(:sid) { SecureRandom.uuid }
  let(:app) do
    Doorkeeper::Application.create!(
      name: 'Rinspace App', redirect_uri: 'com.rinspace.app://oauth',
      scopes: Api::Rinspace::V1::MobileSessionsController::SCOPES.join(' ')
    )
  end
  let(:body) { { client_id: app.uid, client_secret: app.secret, uid: 'mobile-user', sid:, version: 3, auth_time: Time.current.to_i }.to_json }

  around do |example|
    ClimateControl.modify RINSPACE_APP_HMAC_KEY: key, RINSPACE_CONTROL_PLANE_HMAC_KEY: 'b' * 32, OIDC_ISSUER: issuer do
      example.run
    end
  end

  def signed_post
    timestamp = Time.now.to_i.to_s
    nonce = SecureRandom.hex(16)
    canonical = ['POST', path, timestamp, nonce, OpenSSL::Digest::SHA256.hexdigest(body)].join("\n")
    post path, params: body, headers: {
      'Content-Type' => 'application/json', 'X-Rin-Service' => 'rinspace', 'X-Rin-Timestamp' => timestamp,
      'X-Rin-Nonce' => nonce, 'X-Rin-Signature' => OpenSSL::HMAC.hexdigest('SHA256', key, canonical)
    }
  end

  it 'binds the Mastodon token to the current session of the same account' do
    RinspaceIdentityBinding.create!(subject: 'mobile-user', current_handle: user.account.username,
                                  account: user.account, state: 'verified', profile_version: 1)
    parents = instance_double(Rinspace::ParentSessionClient)
    allow(Rinspace::ParentSessionClient).to receive(:new).and_return(parents)
    allow(parents).to receive(:assert_active!).with(issuer:, uid: 'mobile-user', sid:, version: 3, runtime: 'mastodon-api').and_return(true)

    signed_post

    expect(response).to have_http_status(:ok)
    token = Doorkeeper::AccessToken.by_token(response.parsed_body.fetch('access_token'))
    expect(token).to have_attributes(resource_owner_id: user.id, application_id: app.id,
                                     rinspace_parent_uid: 'mobile-user', rinspace_parent_sid: sid,
                                     rinspace_parent_version: 3)
  end

  it 'rejects direct public requests' do
    post path, params: '{}', headers: { 'Content-Type' => 'application/json' }

    expect(response).to have_http_status(:unauthorized)
  end
end
