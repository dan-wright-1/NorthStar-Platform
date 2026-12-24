# NorthStar Retail AI Platform on Snowflake

NorthStar is a fictional retailer with two goals: keep customers from leaving, and handle
routine customer service without breaking its refund and credit rules. This repo builds
the platform for both on Snowflake: a weekly churn list for marketing, and the tools a
service agent uses.

It was first built on AWS in the CS 401R labs. That version, with its evidence, stays in the
course repo (cs401r-dwrigh63). Here the goal is the same outcomes, not the same tools:
each Snowflake piece is checked against what the AWS one achieved.

## Where to start

- [snowflake/docs/build-results.md](snowflake/docs/build-results.md): what has been built,
  what was verified, and what is still open.
- [snowflake/sql/95-checking-guide.sql](snowflake/sql/95-checking-guide.sql): a walkthrough for
  checking the build yourself in Snowsight, with the expected result at each step.
- [snowflake/PLAN.md](snowflake/PLAN.md): the design, the AWS-to-Snowflake mapping, the
  decision log and the Labs 4-7 roadmap.
- [snowflake/docs/aws-to-snowflake-map.md](snowflake/docs/aws-to-snowflake-map.md): each AWS
  lab piece next to the Snowflake piece that replaced it, and how they differ.
- [snowflake/docs/lab4-comparison.md](snowflake/docs/lab4-comparison.md): Lab 4 (tests, CI/CD,
  retraining, experiment tracking) assessed, and compared with the AWS build.
- [snowflake/docs/day1-activation/RUNBOOK.md](snowflake/docs/day1-activation/RUNBOOK.md):
  how the account is set up: a warehouse per workload, spending caps, least-privilege roles.

## Layout

```
snowflake/
  sql/          numbered scripts, run in order with the Snowflake CLI
                  00-12  build the platform    13  the GitHub Actions user (Lab 4)
                                               14  the weekly retrain task (Lab 4)
                                               15  tracked tuning runs (Lab 4)
                  90-96  checks, reviews, the checking guide and the challenger check
                  98-99  one-time migrations
  tests/        Lab 4 pytest suites (data, features, model, fairness), run by
                .github/workflows/lab4-ci.yml on every push to main
  probes/       one-off feasibility checks and an account inventory
  docs/         results, the Day-1 runbook, architecture diagrams, icons
  scripts/      export_icons.ps1 (exports the icon library from the brand template)
  data/
    northstar-raw-sample.csv   163,255 synthetic transactions, loaded by 02-seed-raw.sql
    northstar-policy-docs/     return, shipping, loyalty and FAQ policies, loaded by 09
  models/churn/train.py        the churn training script, run unchanged inside Snowflake (06)
  business-case/               the scenario overview, data dictionary and pitch deck
  prompt_templates/            offer-generation prompts, for when Cortex AI is available
```

## Running it

Scripts run with the [Snowflake CLI](https://docs.snowflake.com/en/developer-guide/snowflake-cli/index)
from the repo root, for example:

```
snow sql -c northstar -f snowflake/sql/01-foundation.sql
```

Each script's header says which role runs it and anything it needs, such as
`-D "repo=..."` for scripts that upload files. Scripts marked ACCOUNTADMIN (monitors,
budget, cost views) are meant for a Snowsight worksheet. Connection settings and keys
stay in `~/.snowflake`, never in this repo.

To build in a new account: as ACCOUNTADMIN in Snowsight, run `00-cli-user.sql`, then
`11-resource-monitors.sql`. That creates the CLI's service user and puts the spending caps
in place before any data is loaded. Then run `01` through `10` with the CLI, in order.
