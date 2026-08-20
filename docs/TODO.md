# TODO

## When `design_system-hdi` goes public

`design_system-hdi` is currently a private GitHub repo, pinned in the `Gemfile` by commit SHA
(`github: "HealthDataInsight/design_system-hdi", ref: "..."`) since it has no released version
tags. Once it's public, remove the now-unnecessary git-auth plumbing this required: in the
`Dockerfile`, drop the `--mount=type=secret,id=github_token` block and the git credential-helper
wrapping around `bundle install` (a plain `RUN bundle install && ...` will work unauthenticated);
in `docker-compose.yml`, drop the service's `secrets: [github_token]` and the top-level
`secrets:` block; and in `bin/conductor-run`, drop the `if [ -z "${GITHUB_TOKEN:-}" ]` block that
shells out to `gh auth token`. Separately, worth checking at that point whether the maintainers
also start publishing it to rubygems.org — if so, switch the Gemfile entry from the pinned git
source to a plain `gem "design_system-hdi", "~> x.y"` version constraint, and once it has real
releases, prefer pinning to a tag over a raw commit SHA.
