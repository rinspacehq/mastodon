# frozen_string_literal: true

class AccountSuggestions::RinspaceSource < AccountSuggestions::Source
  def get(account, limit: DEFAULT_LIMIT)
    personalized = account.user&.settings&.[]('rinspace.personalized_recommendations')
    binding = RinspaceIdentityBinding.find_by(account_id: account.id, state: 'verified')
    status_ids = Rinspace::DiscoveryPool.new.ids(account:, subject: binding&.subject, personalized: !!personalized)
    authors = Rinspace::DiscoveryPool.scope.where(id: status_ids).pluck(:id, :account_id).to_h
    # A prolific author gets their best match, not a sum of all their posts.
    scores = {}
    status_ids.each_with_index { |id, rank| scores[authors[id]] ||= 1.0 / (1 + rank / 10.0) if authors[id] }
    if personalized
      AccountSuggestions::FriendsOfFriendsSource.new.source_query(account, limit: 100).each do |id, frequency, _|
        scores[id] = scores.fetch(id, 0) + [frequency.to_i, 3].min * 0.25
      end
    end
    allowed = eligible_ids(account, scores.keys).to_set
    scores.sort_by { |id, score| [-score, id] }.filter_map { |id, _| [id, personalized ? :similar_to_recently_followed : :most_interactions] if allowed.include?(id) }.first(limit)
  end

  def eligible_ids(account, ids)
    base_account_scope(account).local.where(id: ids).pluck(:id)
  end
end
