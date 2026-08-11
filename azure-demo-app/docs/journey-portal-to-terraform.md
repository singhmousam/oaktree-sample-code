# From the Portal to Terraform: a deployment journey

This document is presentation material — the narrative for walking a room
of participants through *why* this repository has three different ways to
deploy the same application, and what each stage teaches. Every stage
described here has real, runnable artifacts in this repo — this isn't a
hypothetical progression, you can actually demo each one.

## The application, unchanged throughout

Every stage below deploys the same thing: a Storage Account + File Share,
an Azure Function that scans it, Cosmos DB for metadata, a web app (Python
or .NET) with two swappable auth modes, Key Vault for secrets, and a full
monitoring/alerting layer. What changes across the three stages is **how
consistently and repeatably we can stand that up** — not what gets stood
up.

---

## Stage 1: The Azure Portal

**What it looks like:** open the Portal, click "Create a resource" for
each of Storage, Cosmos DB, Key Vault, the Function App, Container Apps
environment... for every single piece, one at a time, filling in forms.

**Why you'd start here:**
- Zero learning curve — anyone can point and click.
- Immediate visual feedback; you can see exactly what you're creating and
  its relationships as you go.
- Great for *exploring* what a service can do, or a one-off proof of
  concept nobody will ever repeat.

**Where it breaks down, in this exact project:**
- **~15 resources**, each with several settings that have to be *exactly*
  right for the identity/RBAC wiring to work (which managed identity gets
  which role, on which scope) — one missed checkbox in a wizard and a
  service silently can't talk to another one.
- **No record of what you did.** Two weeks later, "how was this
  configured?" has no answer except "however I remember clicking through
  it." Onboarding a second engineer means re-explaining the whole thing
  verbally, or worse, them reverse-engineering it from the Portal.
- **Not repeatable.** Need a second environment (staging, another
  region, a demo copy)? You're clicking through the exact same 15
  resources again, by hand, hoping you don't miss a step this time either.
- **No review process.** There's no way to have a colleague look at "the
  diff" before you create a resource — you just create it, and find out
  if it was right afterward.

This is fine for a five-minute experiment. It is not fine for anything a
team depends on.

## Stage 2: Scripts and CLI (`deploy.sh`)

**What it looks like:** `./deploy.sh`. One command, and everything from
Stage 1 gets created via `az` CLI calls in a bash script, in the right
order, with the right parameters, every time.

**What this actually fixes from Stage 1:**
- **It's a file.** `deploy.sh` is 700+ lines of exactly what gets created,
  in what order, with what settings — reviewable in a pull request,
  diffable, versioned in the same repo as the application code it deploys.
- **It's repeatable.** Same command, same result, on a teammate's laptop,
  in CI, six months from now.
- **It has a memory.** `.deploy_state` records the random suffix used for
  resource names, so re-running the script targets the same resources
  instead of creating duplicates — a first, small step toward the
  "current state" idea Terraform builds on properly.
- **It documents itself.** Every `create_*` function is a paragraph of
  comments explaining *why*, not just *what* — see `create_keyvault()`'s
  explanation of why RBAC-mode vaults need a self-granted role before you
  can write to them, for example.

**Where it still breaks down:**
- **It's imperative, not declarative.** The script describes *steps to
  take*, not *the end state you want*. If someone changes a setting by
  hand in the Portal afterward, `deploy.sh` has no way to know or fix
  that — it'll happily create a *second* environment next to the
  drifted one rather than reconcile the drift, because it doesn't
  track "what already exists and how it differs from what I want."
- **No dependency graph.** The script's ordering (`create_resource_group`,
  then `create_acr`, then `create_identities`...) is ordering *we* worked
  out and hard-coded by hand. Terraform derives this automatically from
  resource references — get the order wrong in a hand-written script and
  you find out at runtime, potentially halfway through a deploy.
- **Partial failure is genuinely hard.** If `deploy.sh` fails on step 12 of
  20, what state is the environment in? The script does its best (each
  `create_*` function is written to be safe to re-run), but there's no
  systematic guarantee, and every guarantee that does exist was hand-built
  by whoever wrote that function.
- **No plan before apply.** You find out what's going to happen by reading
  the script (or running it) — there's no equivalent of "show me exactly
  what would change, without changing anything yet."
- **Cross-cloud, cross-tool portability is zero.** This is 100%
  Azure-CLI-specific bash. None of the logic, patterns, or investment
  transfers to a different cloud or a different way of managing this
  same infrastructure.

This is a huge, genuine improvement over Stage 1, and for a project this
size, entirely adequate for a training demo. It's also close to where a
lot of real teams get stuck for a long time — "we have scripts" often
becomes the permanent state, not a stepping stone. That's usually a
mistake once the infrastructure gets big enough or has to be repeated
often enough.

## Stage 3: Terraform (`terraform/`)

**What it looks like:** the exact same ~50 resources, described
declaratively in `.tf` files. `terraform plan` shows you precisely what
would change before anything does. `terraform apply` makes reality match
the configuration — whether that means creating something new, updating
something that drifted, or leaving something untouched because it already
matches.

**What this fixes, on top of everything Stage 2 already fixed:**

- **State.** Terraform keeps a record (`terraform.tfstate`, in this repo's
  case stored in a remote Azure Storage backend — see
  `terraform/bootstrap/`) of exactly what it created and its current
  properties. Every `plan`/`apply` compares that record against both your
  `.tf` files *and* the real Azure resources, and shows you the difference
  — including drift someone introduced by hand in the Portal, which
  `deploy.sh` would have no way to detect.
- **A real dependency graph.** Terraform reads the references between
  resources (`azurerm_container_app.main` reads
  `azurerm_user_assigned_identity.api.id`) and works out creation order
  itself. Add a new resource with a new dependency, and you never have to
  manually figure out "where in the script does this go."
- **Plan before apply, always.** Every change — one resource or fifty —
  gets a dry-run diff first. This is the single biggest practical
  difference for a production team: nothing changes in Azure without a
  human (or a CI/CD approval gate) seeing exactly what will change,
  first.
- **Modularity and reuse.** The same `terraform/` configuration, with
  different `.tfvars`, stands up a second, third, or tenth environment —
  no copy-pasting a script and manually changing names throughout.
  (This repo doesn't split into reusable child modules — see "What this
  repo does and doesn't demonstrate" below — but the pattern extends
  naturally to modules when you have several environments or several
  teams sharing patterns.)
- **A real ecosystem.** `terraform plan` output reviews cleanly in a pull
  request. `terraform fmt` enforces consistent style automatically. Tools
  like `tflint`, `checkov`, or `tfsec` can scan the configuration for
  security/compliance issues *before* anything is created — try attaching
  static analysis to a bash script and see how far you get.
- **Portability of the skill, not just the code.** The mental model —
  declare desired state, let the tool reconcile — is the same whether
  you're targeting Azure, AWS, GCP, Kubernetes, or all of them in one
  organization. The specific `azurerm_*` resource types are Azure-specific;
  the discipline isn't.

**What this repo does and doesn't demonstrate:**
This Terraform configuration is intentionally a single flat root module —
appropriate for one application's infrastructure, and easier to read
end-to-end for a training demo. A larger organization managing many
applications would typically extract reusable pieces (a
"container-app-with-managed-identity" module, a "cosmos-table-account"
module) used across many root configurations. The concepts transfer
directly; this repo just doesn't need that extra layer to make the point.

**What's genuinely harder about Terraform than a bash script**, in the
interest of a fair comparison:
- The learning curve is real — HCL syntax, the resource/data source
  distinction, state management, and provider-specific quirks (see this
  config's `azapi_resource` for one) all have to be learned.
- The chicken-and-egg problem of "where does Terraform's own state live"
  needs solving once per environment (`terraform/bootstrap/` in this
  repo) — a bash script has no equivalent bootstrapping problem, it just
  runs.
- Debugging a failed `apply` sometimes means reading a provider's
  interpretation of an Azure API error, one layer removed from the API
  call itself — `deploy.sh`'s `az` commands fail with Azure's error
  message directly, nothing in between.

## Presenting this as a demo

A suggested flow, live:

1. Show the Portal's resource creation wizard for one resource (say, Key
   Vault) — count the number of fields, ask "how confident are you this
   is identical to how the last one was configured?"
2. Show the equivalent 10 lines in `deploy.sh`'s `create_keyvault()` —
   same settings, in a file, in git history, with a comment explaining
   the RBAC self-grant quirk.
3. Run `./deploy.sh` (or show a recording — it takes ~15 minutes) and
   narrate what's happening as each `create_*` function logs its step.
4. Show the equivalent Terraform (`terraform/keyvault.tf`), then run
   `terraform plan` and point at the "Plan: N to add, 0 to change, 0 to
   destroy" line — ask "what does `deploy.sh` show you before it starts
   creating things?" (Nothing — it just starts.)
5. Make one small change (e.g. bump `log_analytics_retention_days`) in
   `terraform.tfvars` and run `terraform plan` again — show that only
   that one resource shows as "will be updated," nothing else.
6. Close with the CI/CD pipeline (`azure-pipelines.yml`) actually running
   `plan` on a pull request, so the "no review process" problem from
   Stage 1 has a concrete, visible fix.
