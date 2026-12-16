# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Rinspace::EnsureIdentityService do
  subject(:service) { described_class.new }

  it 'pre-creates one stable OIDC identity and replays idempotently' do
    first = service.call(subject: 'uid-1', handle: 'alice', display_name: 'Alice', avatar_url: '', bio: 'Writer', version: 1)
    second = service.call(subject: 'uid-1', handle: 'alice', display_name: 'Alice', avatar_url: '', bio: 'Writer', version: 1)

    expect(second.account.id).to eq(first.account.id)
    expect(Identity.find_by(provider: 'openid_connect', uid: 'uid-1').user.account_id).to eq(first.account.id)
    expect(RinspaceIdentityBinding.where(subject: 'uid-1').count).to eq(1)
    expect(first.account.discoverable).to be true
  end

  it 'initializes legacy nil discoverability without overriding an explicit opt-out' do
    result = service.call(subject: 'uid-discoverable', handle: 'discoverable', display_name: '', avatar_url: '', bio: '', version: 1)
    result.account.update_column(:discoverable, false)

    replayed = service.call(subject: 'uid-discoverable', handle: 'discoverable', display_name: '', avatar_url: '', bio: '', version: 1)

    expect(replayed.account.discoverable).to be false
  end

  it 'rejects profile media outside the explicit trust boundary' do
    expect do
      service.call(subject: 'uid-avatar', handle: 'avatar', display_name: '', avatar_url: 'https://example.org/avatar.png', bio: '', version: 1)
    end.to raise_error(ArgumentError, 'avatar URL is outside the local trust boundary')

    expect do
      service.call(subject: 'uid-header', handle: 'header', display_name: '', avatar_url: '', header_url: 'https://example.org/header.png', bio: '', version: 1)
    end.to raise_error(ArgumentError, 'header URL is outside the local trust boundary')
  end

  it 'keeps the shared bio limit and verifies the expected account before any update' do
    ClimateControl.modify RINSPACE_IDENTITY_STRICT: 'true' do
      args = { subject: 'shared', handle: 'reader', display_name: 'Reader', bio: '文' * 5_000, avatar_url: '', version: 1 }
      account = service.call(**args).account
      expect(account.note).to eq(args[:bio])
      expect { service.call(**args, expected_account_id: account.id + 1, display_name: 'Other') }.to raise_error(ActiveRecord::RecordNotUnique)
      expect(account.reload.display_name).to eq('Reader')
      expect { service.call(**args, bio: '文' * 5_001) }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  it 'projects, preserves, and explicitly clears a shared profile header' do
    header_url = 'https://assets.example.org/header.png'
    previous_hosts = ENV.fetch('RINSPACE_PROFILE_MEDIA_HOSTS', nil)
    ENV['RINSPACE_PROFILE_MEDIA_HOSTS'] = 'assets.example.org'
    Mastodon::RinspaceLocalOnly.instance_variable_set(:@profile_media_hosts, nil)
    stub_request(:get, header_url).to_return(request_fixture('avatar.txt'))

    projected = service.call(subject: 'uid-cover', handle: 'covered', display_name: '', avatar_url: '', header_url:, bio: '', version: 1)
    expect(projected.account.header_file_name).to be_present

    preserved = service.call(subject: 'uid-cover', handle: 'covered', display_name: '', avatar_url: '', bio: '', version: 2)
    expect(preserved.account.header_file_name).to eq(projected.account.header_file_name)

    cleared = service.call(subject: 'uid-cover', handle: 'covered', display_name: '', avatar_url: '', header_url: '', bio: '', version: 3)
    expect(cleared.account.header_file_name).to be_nil
    expect(cleared.account.header_remote_url).to be_blank
  ensure
    ENV['RINSPACE_PROFILE_MEDIA_HOSTS'] = previous_hosts
    Mastodon::RinspaceLocalOnly.instance_variable_set(:@profile_media_hosts, nil)
  end

  it 'projects, preserves, and explicitly clears a shared profile avatar' do
    avatar_url = 'https://assets.example.org/avatar.png'
    previous_hosts = ENV.fetch('RINSPACE_PROFILE_MEDIA_HOSTS', nil)
    ENV['RINSPACE_PROFILE_MEDIA_HOSTS'] = 'assets.example.org'
    Mastodon::RinspaceLocalOnly.instance_variable_set(:@profile_media_hosts, nil)
    stub_request(:get, avatar_url).to_return(request_fixture('avatar.txt'))

    projected = service.call(subject: 'uid-avatar-clear', handle: 'avatarclear', display_name: '', avatar_url:, bio: '', version: 1)
    expect(projected.account.avatar_file_name).to be_present

    preserved = service.call(subject: 'uid-avatar-clear', handle: 'avatarclear', display_name: '', avatar_url: nil, bio: '', version: 2)
    expect(preserved.account.avatar_file_name).to eq(projected.account.avatar_file_name)

    stub_request(:get, 'https://assets.example.org/missing.png').to_return(status: 503)
    expect do
      service.call(subject: 'uid-avatar-clear', handle: 'avatarclear', display_name: 'Rejected', avatar_url: 'https://assets.example.org/missing.png', bio: '', version: 3)
    end.to raise_error(described_class::MediaUnavailable)
    expect(preserved.account.reload.avatar_remote_url).to eq(avatar_url)
    expect(RinspaceIdentityBinding.find_by!(subject: 'uid-avatar-clear').profile_version).to eq(2)

    cleared = service.call(subject: 'uid-avatar-clear', handle: 'avatarclear', display_name: '', avatar_url: '', bio: '', version: 3)
    expect(cleared.account.avatar_file_name).to be_nil
    expect(cleared.account.avatar_remote_url).to be_blank
  ensure
    ENV['RINSPACE_PROFILE_MEDIA_HOSTS'] = previous_hosts
    Mastodon::RinspaceLocalOnly.instance_variable_set(:@profile_media_hosts, nil)
  end

  it 'renames the same account and leaves the old handle reusable' do
    original = service.call(subject: 'uid-2', handle: 'before', display_name: 'Before', avatar_url: '', bio: '', version: 1)
    renamed = service.call(subject: 'uid-2', handle: 'after', display_name: 'After', avatar_url: '', bio: '', version: 2)

    expect(renamed.account.id).to eq(original.account.id)
    expect(renamed.account.username).to eq('after')
    expect(Account.local.exists?(username: 'before')).to be false
  end

  it 'keeps a single account when the shared username contains a hyphen or reaches 32 characters' do
    allow(Mastodon::RinspaceLocalOnly).to receive(:enabled?).and_return(true)

    long_handle = "#{'a' * 15}-#{'b' * 16}"
    first = service.call(subject: 'uid-shared-handle', handle: 'archive-reader', display_name: '', avatar_url: nil, bio: '', version: 1)
    replay = service.call(subject: 'uid-shared-handle', handle: 'archive-reader', display_name: '', avatar_url: nil, bio: '', version: 1)
    renamed = service.call(subject: 'uid-shared-handle', handle: long_handle, display_name: '', avatar_url: nil, bio: '', version: 2)

    expect(replay.account.id).to eq(first.account.id)
    expect(renamed.account).to have_attributes(id: first.account.id, username: long_handle)
    expect(Account.from_text("Hello @#{long_handle}!")).to eq([renamed.account])
    expect(Identity.find_by!(provider: 'openid_connect', uid: 'uid-shared-handle').user.account_id).to eq(first.account.id)
  end

  it 'fails closed when a handle belongs to another identity' do
    service.call(subject: 'uid-3', handle: 'taken', display_name: '', avatar_url: '', bio: '', version: 1)

    expect do
      service.call(subject: 'uid-4', handle: 'taken', display_name: '', avatar_url: '', bio: '', version: 1)
    end.to raise_error(ActiveRecord::RecordNotUnique)
    expect(Identity.find_by(provider: 'openid_connect', uid: 'uid-4')).to be_nil
  end

  it 'rejects an invalid legacy handle instead of creating a second account' do
    expect do
      service.call(subject: 'uid-invalid-handle', handle: 'a' * 33, display_name: '', avatar_url: nil, bio: '', version: 1)
    end.to raise_error(ArgumentError, 'invalid handle')

    expect(Identity.find_by(provider: 'openid_connect', uid: 'uid-invalid-handle')).to be_nil
  end

  it 'preserves a local moderation disable during a profile refresh' do
    args = { subject: 'moderated', handle: 'moderated', display_name: 'Reader', avatar_url: '', bio: '' }
    account = service.call(**args, version: 1).account
    account.user.disable!
    service.call(**args, version: 2)
    expect(account.user.reload).to be_disabled
  end

  it 'disables a bound user without deleting identity evidence' do
    service.call(subject: 'uid-5', handle: 'disabled_user', display_name: '', avatar_url: '', bio: '', version: 1)
    result = service.call(subject: 'uid-5', handle: 'disabled_user', display_name: '', avatar_url: '', bio: '', version: 2, state: 'disabled')

    expect(result.account.user).to be_disabled
    expect(RinspaceIdentityBinding.find_by(subject: 'uid-5')).to have_attributes(state: 'disabled')
  end

  it 'ignores stale events and treats deletion as a terminal identity state' do
    service.call(subject: 'uid-6', handle: 'stable', display_name: 'Current', avatar_url: '', bio: '', version: 3, state: 'deleted')

    stale = service.call(subject: 'uid-6', handle: 'stale', display_name: 'Stale', avatar_url: '', bio: '', version: 2, state: 'active')
    expect(stale.account.username).to eq('stable')
    expect(stale.account.user).to be_disabled

    expect do
      service.call(subject: 'uid-6', handle: 'stable', display_name: 'Current', avatar_url: '', bio: '', version: 4, state: 'active')
    end.to raise_error(ActiveRecord::RecordInvalid)
  end

  it 'rejects conflicting payloads that reuse one version' do
    service.call(subject: 'uid-7', handle: 'versioned', display_name: '', avatar_url: '', bio: '', version: 1)

    expect do
      service.call(subject: 'uid-7', handle: 'different', display_name: '', avatar_url: '', bio: '', version: 1)
    end.to raise_error(ActiveRecord::RecordInvalid)
  end
end
