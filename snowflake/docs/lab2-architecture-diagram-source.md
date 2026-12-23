# Lab 2 Snowflake Architecture Diagram: Source

Built in Lucidchart. The editable original:

https://lucid.app/lucidchart/75bc6385-1cd4-49ca-bafa-535fbed0f11c/edit

The document ("NorthStar Labs 2-3 - Snowflake Data Platform") has three tabs:

| Tab | Export in this folder | What it shows |
|---|---|---|
| **Labs 2-3 - v3 (data movement + roles)** | `labs2-3-data-movement.png` | Where the data moves and who can touch it. A shared foundation in the middle (pipeline from raw data to the Feature Store, plus the data both objectives use: orders, credit ledger, policy docs) with one lane per business objective: retention above (churn model, weekly scores, planned offers), service below (Cortex Agent and its tools). Each band lists the roles allowed in it. Objectives follow the Snowflake SE's framing (2026-10-23). |
| Lab 2 - v2 (detailed) | `lab2-architecture-diagram.png` | Every object, role and grant, laid out on the AWS reference's structure. |
| Lab 2 - v1 (superseded 2026-10-23) | (none; in git history) | The first version, drawn against our own lineage diagram. |

Why one diagram with a shared foundation instead of a silo per objective: both objectives
read the same features, policy docs and customer data, and a single credit ledger can cap
what a customer is given across offers and agent credits (D11). Separate silos would hide that
reuse, which is the main argument for building on one platform.

Icons on v3 are Snowflake's official icons from `icons/` (see `icons/README.md` for the
mapping), loaded by URL pinned to commit `9f72792`, so they keep working after the
`snowflake-icons` branch is merged (use a regular merge, not a squash) and deleted. Two are not
Snowflake icons: the Python logo (Train) and a Material upload icon (Load once; the template
has no manual-upload icon). Lab numbers appear only in the document title, never on the
diagram.

Counterpart to the instructor's AWS Lab 2 reference diagram,
`docs/lab_2/reference/northstar-lab2-platform-architecture.drawio.png` (a draw.io PNG with the
editable diagram embedded; open it in draw.io). The reference is the source of truth for what
the AWS platform looks like, so this diagram follows its layout and its step numbers:

- Steps 1-10 are the data flow. Each has a Snowflake-native equivalent with the same number.
- Steps 11-13 (Glue workers in the VPC, private egress, NAT) have no equivalent and are
  listed in the "Not needed on Snowflake" box.
- The reference's columns map to: S3 prefixes -> schemas in `NORTHSTAR_DEV`; Glue -> SQL
  objects (task, gate procedure, feature view); VPC -> warehouses and resource monitor (no
  network policy, PLAN.md D13); SageMaker Feature Store -> Snowflake Feature Store; the IAM and
  CloudWatch strip -> roles with grants and Snowflake monitoring.
- The reference's orange network-path note has a counterpart ("Where the control lives").
- The data already lives in Snowflake (assumption A1 in `../PLAN.md`), so getting it there is
  out of scope. The flow starts at `RAW.TRANSACTIONS_RAW`, kept dirty (all strings, as
  delivered) so the transform, contract and `data_sha256` parity test see the same input as
  AWS. For now the table is seeded once from `northstar-raw-sample.csv` (`PUT` to a stage, then
  `COPY INTO`); there is no data generator yet. Step 1 is grey because it is that one-time seed.

Changes from v1 (2026-10-08, kept as page 2 of the Lucid document): re-laid out on the
reference's structure and step numbers, retention mapped rule by rule to the AWS lifecycle
rules, and `MODEL_MONITOR` narrowed to read `ML` only to match the AWS ModelMonitor role
(`artifacts/` only). v1 also granted it `FEATURES` read.

Dashed grey boxes are not needed, not yet built, or blocked on the trial (online feature
store: hybrid tables; DMFs: decision D8 in `../PLAN.md`).
