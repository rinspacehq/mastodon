# Rinspace discovery

The Rinspace local-only runtime uses a bounded pool of approved public statuses,
recent activity from distinct people, topic interests and Gorse candidates.
Lifetime views and follower counts do not determine the order. Re-ranking applies
a soft creator/repeated-text penalty, so a small community can still fill a page.
Outside local-only mode, upstream trends and suggestion sources remain unchanged.

Account suggestions reuse Mastodon's native follow, pending-request, block, mute,
domain-block, discoverability and dismissal filters. These permissions are checked
again when cached IDs are delivered. The existing v1/v2 serializers are retained.
Personalization can be disabled with the existing Rinspace preferences API.

`/api/rinspace/v1/discovery/policy` is an internal, service-HMAC-authenticated POST.
It accepts one shared subject and at most 500 candidate subjects. It returns only
`personalized`, `excludedSubjects` and `excludedUsers`; Mastodon remains the social
permission authority. Public account data, credentials and status text are absent.

The periodic worker repairs candidate metadata and recent interaction projections
without editing source facts. Feedback uses PUT, preserves source timestamps and
rechecks the current like/bookmark/reply/repost state when a queued event runs.
Status commit callbacks use one registration for create/update/destroy because
Active Record deduplicates identical callback method names.

`script/rinspace-discovery-check.rb` exercises real Active Record transactions,
privacy, state replay, ranked/deleted cursors, suggestions and signed HTTP routes.
Run it through `bin/rails runner` after loading `db/schema.rb` into a fresh isolated
PostgreSQL database whose name ends in `_test`, with `LOCAL_DOMAIN=example.test`
and a separate Redis instance. It runs on the production dependency bundle and
needs no asset compilation or test-only gems. All identities are test fixtures.
