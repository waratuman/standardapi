source "https://rubygems.org"

# Specify your gem's dependencies in sunstone.gemspec
gemspec

# Pin minitest to 5.x until Rails is compatible with minitest 6.0's API changes
gem 'minitest', '~> 5.0'

# TODO: Remove once these releases are published; until then test against
# their release PRs.
gem 'arel-extensions', github: 'malomalo/arel-extensions', branch: 'release-10.0.0'
gem 'activerecord-sort', github: 'malomalo/activerecord-sort', branch: 'release-9.0.0'
gem 'activerecord-filter', github: 'malomalo/activerecord-filter', branch: 'release-10.0.0'
