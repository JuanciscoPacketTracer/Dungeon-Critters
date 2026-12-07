## Agent skills

### Issue tracker

Issues are tracked in this repository's GitHub Issues. See `docs/agents/issue-tracker.md`.

### Domain docs

Uses a single-context domain-doc layout. See `docs/agents/domain.md`.

### Cloud saves and ranking

Before planning or implementing save upload, restore, or leaderboard work, read
`ROADMAP-NUBE-RANKING.md`. Consult
`docs/archive/ROADMAP-NUBE-RANKING-ESTRUCTURADO-ANTERIOR.md` only when
explicitly evaluating that former approach.

## Autonomous issue execution

Agents are expected to work autonomously to complete assigned GitHub issues and their acceptance criteria.

### Project context

- GitHub Issues, their comments, parent issues, dependencies, and approved Wayfinder decisions are the canonical source of project requirements.
- Inspect the relevant issue hierarchy before making technical decisions.
- Respect the established architecture, domain model, and previously approved decisions.
- An issue defines the required outcome, not necessarily the implementation approach.

### Technical autonomy

Agents are authorized to:

- Research technical alternatives and select appropriate solutions.
- Inspect the repository and relevant dependencies.
- Design, implement, refactor, and optimize code within the assigned issue's scope.
- Create and modify tests, fixtures, scripts, and documentation required by the issue.
- Execute relevant automated, integration, and environment-specific tests.
- Diagnose failures, correct defects, and repeat tests without requesting approval after every iteration.
- Make reasonable technical decisions when requirements do not prescribe a specific implementation.

Prefer the simplest maintainable solution that satisfies the acceptance criteria.

### Scope protection

- Keep changes focused on the assigned issue.
- Inspect Git status and existing diffs before modifying files.
- Preserve pre-existing modifications, untracked files, and unrelated work.
- Never discard, reset, overwrite, or revert unrelated user changes.
- Do not silently expand the issue's scope.
- If completion requires changing an approved architectural decision or unrelated issue, explain the dependency and request authorization.
- Do not modify GitHub issue descriptions, acceptance criteria, dependencies, labels, or project decisions without explicit authorization.

### Testing and evidence

- Execute tests appropriate to the implementation and target environment.
- Prefer reproducible evidence over assumptions.
- Distinguish executed tests, failed tests, skipped tests, and unverified capabilities.
- Never claim compatibility with an environment that has not been tested.
- Do not hide failures or weaken tests to obtain passing results.
- Document relevant security, performance, compatibility, and operational limitations.
- Fix discovered defects when they fall within the assigned scope.

### Approval boundaries

Explicit user approval is required before:

- Changing approved architectural or domain decisions.
- Expanding work into unrelated issues.
- Modifying unrelated user changes.
- Performing destructive operations or deleting user data.
- Committing, pushing, merging, releasing, or deploying.
- Using production credentials or performing actions against production services.
- Modifying GitHub Issues or project planning.

Normal local development, implementation, and testing within the assigned scope do not require repeated approval.

### Completion report

When work is complete, report:

1. Objective and acceptance criteria addressed.
2. Technical decisions and justification.
3. Files created, modified, or deleted.
4. Tests executed and exact results.
5. Acceptance criteria satisfied, partially satisfied, or blocked.
6. Remaining limitations and risks.
7. Required manual verification.
8. Git status and confirmation that no commit or push was performed.

Do not declare an issue complete while mandatory acceptance criteria remain unverified.