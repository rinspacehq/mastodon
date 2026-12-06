# frozen_string_literal: true

# Bounded re-ranking; lifetime follower/view counts are deliberately absent.
class Rinspace::DiscoveryRanker
  VERSION = 'discovery-1'

  def call(candidates, now: Time.now.utc)
    remaining = candidates.uniq { |c| c.fetch(:id) }.map do |c|
      age = [(now - c.fetch(:created_at)) / 3600.0, 0].max
      activity_age = [(now - c.fetch(:activity_at, c.fetch(:created_at))) / 3600.0, 0].max
      engagement = [c.fetch(:engagement, 0).to_f, 0].max
      score = (1 + Math.log1p(engagement)) / ((activity_age + 4)**0.65)
      score += 0.2 / ((age + 2)**0.5)
      score += c.fetch(:affinity, 0).to_f.clamp(0, 0.4)
      [c, score]
    end
    authors = Hash.new(0)
    fingerprints = Hash.new(0)
    result = []
    until remaining.empty?
      best = remaining.max_by do |c, score|
        penalty = 1 + authors[c[:author_id]] * 1.5
        penalty *= 1 + fingerprints[c[:fingerprint]] * 3 if c[:fingerprint]
        [score / penalty, c[:id].to_i]
      end
      remaining.delete(best)
      c = best.first
      authors[c[:author_id]] += 1
      fingerprints[c[:fingerprint]] += 1 if c[:fingerprint]
      result << c.fetch(:id)
    end
    result
  end
end
