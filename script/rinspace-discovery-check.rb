# frozen_string_literal: true

# Run with `bin/rails runner script/rinspace-discovery-check.rb` against a fresh,
# isolated schema loaded from db/schema.rb. Never run against user data.
raise 'isolated test database required' unless ENV['DB_NAME'].to_s.end_with?('_test') && ENV['LOCAL_DOMAIN'] == 'example.test'

require 'json'
require 'digest'

def check(condition, message)
  raise message unless condition
end

class << Rinspace::RecommendationSyncWorker
  attr_accessor :recorded
  def perform_async(id)
    (self.recorded ||= []) << id
  end
end
class << Rinspace::GorseClient
  attr_accessor :ranked, :messages
end
class Rinspace::GorseClient
  def recommend(**)
    self.class.ranked || []
  end

  private

  def request(message, payload = nil)
    (self.class.messages ||= []) << [message.method, message.path, payload]
    true
  end
end

viewer = Account.create!(username: 'discovery_viewer', discoverable: true)
author = Account.create!(username: 'discovery_author', discoverable: true)
other = Account.create!(username: 'discovery_other', discoverable: true)
hidden = Account.create!(username: 'discovery_hidden', discoverable: false)
pending = Account.create!(username: 'discovery_pending', discoverable: true, locked: true)
User.insert_all!([viewer, author, other, hidden, pending].map { |a| { account_id: a.id, email: "#{a.username}@example.test", approved: true, confirmed_at: Time.now.utc, created_at: Time.now.utc, updated_at: Time.now.utc } })
old = Status.create!(account: author, text: 'Older but valid', visibility: :public, rinspace_review_state: 'approved', created_at: 3.days.ago)
newer = Status.create!(account: author, text: 'Newer but from the same author', visibility: :public, rinspace_review_state: 'approved')
independent = Status.create!(account: other, text: 'A different creator', visibility: :public, rinspace_review_state: 'approved')
private_status = Status.create!(account: author, text: 'Never disclose this', visibility: :private, rinspace_review_state: 'approved')
unlisted = Status.create!(account: hidden, text: 'Not discoverable', visibility: :public, rinspace_review_state: 'approved')
check(Rinspace::RecommendationSyncWorker.recorded.count(old.id) == 1, 'create callback missing or duplicated')
old.update!(text: 'Updated valid text')
check(Rinspace::RecommendationSyncWorker.recorded.count(old.id) == 2, 'update callback missing or duplicated')
before_rollback = Rinspace::RecommendationSyncWorker.recorded.size
Status.transaction do
  old.update!(text: 'This transaction is rolled back')
  raise ActiveRecord::Rollback
end
check(Rinspace::RecommendationSyncWorker.recorded.size == before_rollback, 'rolled-back write reached recommendations')

Rinspace::RecommendationSyncWorker.new.perform(private_status.id)
Rinspace::RecommendationSyncWorker.new.perform(old.id)
messages = Rinspace::GorseClient.messages
check(messages[-2][2].first[:IsHidden], 'private status is indexed')
check(!messages[-1][2].first[:IsHidden], 'public status missing')
check(messages[-1][2].first[:Categories].include?('world:inner'), 'world boundary missing')
Rinspace::GorseClient.new.feedback(subject: 'test-viewer', status_id: old.id, feedback_type: 'like')
check(Rinspace::GorseClient.messages.last[0] == 'PUT', 'retry would accumulate feedback')

pool = Rinspace::DiscoveryPool.new.ids(account: viewer, personalized: false)
check(pool.include?(old.id) && pool.include?(independent.id), 'public pool incomplete')
check(!pool.include?(private_status.id) && !pool.include?(unlisted.id), 'private/hidden status in pool')
check(pool.first(2).map { |id| Status.find(id).account_id }.uniq.size == 2, 'first page monopolized by one author')

# Force a learned order with non-monotonic snowflake IDs.
key = "rinspace/discovery/#{Rinspace::DiscoveryRanker::VERSION}/#{viewer.id}/false"
Rails.cache.write(key, [old.id, newer.id, independent.id], expires_in: 10.minutes)
service = Rinspace::RecommendationService.new
page = service.call(account: viewer, subject: nil, personalized: false, limit: 1)
check(page.map(&:id) == [old.id], 'snapshot order lost')
second = service.call(account: viewer, subject: nil, personalized: false, limit: 1, max_id: old.id)
check(second.map(&:id) == [newer.id], 'rank cursor incorrectly compares numeric IDs')
old.destroy!
check(Rinspace::RecommendationSyncWorker.recorded.count(old.id) == 3, 'destroy callback missing')
check(service.call(account: viewer, subject: nil, personalized: false, limit: 1, max_id: old.id).map(&:id) == [newer.id], 'deleted cursor cannot resume snapshot')
viewer.block!(author)
check(service.call(account: viewer, subject: nil, personalized: false, limit: 10).map(&:id) == [independent.id], 'cached permissions disclose blocked author')
viewer.unblock!(author)

source = AccountSuggestions::RinspaceSource.new
eligible = source.eligible_ids(viewer, [viewer.id, author.id, other.id, hidden.id])
check(eligible.sort == [author.id, other.id].sort, "suggestion discoverability or self exclusion failed: #{eligible.inspect}")
viewer.follow!(author)
check(!source.eligible_ids(viewer, [author.id]).include?(author.id), 'already followed account suggested')
FollowRecommendationMute.create!(account: viewer, target_account: other)
check(source.eligible_ids(viewer, [other.id]).empty?, 'dismissed suggestion returns')
FollowRequest.create!(account: viewer, target_account: pending)
check(source.eligible_ids(viewer, [pending.id]).empty?, 'pending follow request suggested')

# Delayed/retried events must reflect the current fact, not the queued boolean.
RinspaceIdentityBinding.create!(subject: 'check-viewer', account: viewer, current_handle: viewer.username, profile_version: 1, state: 'verified')
RinspaceIdentityBinding.create!(subject: 'check-author', account: author, current_handle: author.username, profile_version: 1, state: 'verified')
like = Favourite.create!(account: viewer, status: newer, created_at: 2.days.ago)
worker = Rinspace::RecommendationFeedbackWorker.new
worker.perform('like', viewer.id, newer.id, true)
check(Rinspace::GorseClient.messages.last[0] == 'PUT', 'active like not projected')
check(Rinspace::GorseClient.messages.last[2].first[:Timestamp] == like.created_at.utc.iso8601, 'backfill rewrites interaction time')
like.destroy!
worker.perform('like', viewer.id, newer.id, true)
check(Rinspace::GorseClient.messages.last[0] == 'DELETE', 'stale retry revives cancelled like')

# An old removal event cannot turn a current self-like into a quality vote.
self_like = Favourite.create!(account: author, status: newer)
message_count = Rinspace::GorseClient.messages.size
worker.perform('like', author.id, newer.id, false)
check(Rinspace::GorseClient.messages.size == message_count, 'out-of-order event projects self-like')
self_like.destroy!

# Exercise actual routes and the actual service-HMAC verifier.
require 'action_dispatch/testing/integration'
require 'openssl'
session = ActionDispatch::Integration::Session.new(Rails.application)
session.https!
session.host!('example.test')
path = '/api/rinspace/v1/discovery/policy'
body = JSON.generate(subject: 'check-viewer', subjects: ['check-author', 'unknown-subject'])
session.post(path, params: body, headers: { 'CONTENT_TYPE' => 'application/json' })
check(session.response.status == 401, 'policy endpoint accepts unsigned requests')
viewer.block!(author)
timestamp = Time.now.to_i
nonce = 'isolated-discovery-hmac-nonce'
canonical = ['POST', path, timestamp, nonce, OpenSSL::Digest::SHA256.hexdigest(body)].join("\n")
signature = OpenSSL::HMAC.hexdigest('SHA256', ENV.fetch('RINSPACE_APP_HMAC_KEY'), canonical)
session.post(path, params: body, headers: { 'CONTENT_TYPE' => 'application/json', 'X-Rin-Service' => 'rinspace', 'X-Rin-Timestamp' => timestamp.to_s, 'X-Rin-Nonce' => nonce, 'X-Rin-Signature' => signature })
check(session.response.status == 200, "signed policy failed: #{session.response.status} #{session.response.body.first(200)}")
policy = JSON.parse(session.response.body)
check(policy['excludedSubjects'].include?('check-author') && policy['excludedUsers'].include?('check-author'), 'cross-world block filter missing')
check(policy.keys.sort == %w[excludedSubjects excludedUsers personalized], 'policy exposes profile details')

now = Time.now.utc
ranked = Rinspace::DiscoveryRanker.new.call([
  { id: 1, author_id: 1, created_at: now - 100, engagement: 20 },
  { id: 2, author_id: 1, created_at: now - 100 },
  { id: 3, author_id: 2, created_at: now - 100 },
], now:)
check(ranked == [1, 3, 2], 'recent quality / creator diversification regressed')

# A production default order must not reverse an ascending keyset scan. Exercise
# more than one batch, including a discarded record whose callback was missed.
Status.class_eval { default_scope { order(id: :desc) } }
start_id = Status.with_discarded.maximum(:id) + 1000
now = Time.now.utc
Status.insert_all!(Array.new(130) do |i|
  { id: start_id + i, account_id: author.id, text: "Reconcile sample #{i}", local: true,
    visibility: 0, rinspace_review_state: 'approved', created_at: now, updated_at: now }
end)
discarded_id = start_id + 5
Status.with_discarded.where(id: discarded_id).update_all(deleted_at: now)
expected_ids = Status.with_discarded.local.reorder(:id).pluck(:id)
class << Rinspace::RecommendationReconcileWorker
  attr_accessor :queued
  def perform_in(_delay, *args)
    (self.queued ||= []) << args
  end
end
Rinspace::GorseClient.messages = []
pending_batches = [[]]
batch_count = 0
until pending_batches.empty?
  Rinspace::RecommendationReconcileWorker.new.perform(*pending_batches.shift)
  pending_batches.concat(Rinspace::RecommendationReconcileWorker.queued || [])
  Rinspace::RecommendationReconcileWorker.queued = []
  batch_count += 1
  check(batch_count <= 4, 'reconciliation repeats a keyset batch')
end
projected = Rinspace::GorseClient.messages.select { |_, path, _| path == '/api/items' }.flat_map { |_, _, payload| payload }
check(projected.map { |item| item[:ItemId] }.sort == expected_ids.map { |id| "mastodon-status:#{id}" }.sort, 'reconciliation omits or repeats statuses across batches')
check(projected.find { |item| item[:ItemId] == "mastodon-status:#{discarded_id}" }&.fetch(:IsHidden), 'missed withdrawal remains visible')
puts JSON.generate(ok: true, checks: %w[create update destroy rollback visibility world put privacy creator_diversity ranked_cursor deleted_anchor following dismissed_suggestions hmac delayed_event source_timestamp ascending_reconciliation discarded_reconciliation], candidate_count: pool.size, reconciled_count: projected.size)
