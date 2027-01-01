# Reach — instructions for Claude Code

## "continue" command

When the user says **"continue"** (or similar), read `TASKS.md` in the
repo root, take the next unchecked task, and do it fully:

1. Implement the fix/feature on branch `fix/p0-completion`.
2. Add/adjust tests; run `flutter analyze` (0 errors) and `flutter test`
   (backend tests too when backend changes).
3. Mark the task `[x]` in `TASKS.md` (add any found-not-fixed items as
   new unchecked tasks in sensible order).
4. Commit + push to `fix/p0-completion`.
5. Report short: what changed, test counts, commit hash, limits.
   One task per "continue". Stop and ask if a decision is needed.

## Ownership and hard rules

- Reach is owned by Durgareddy's brother **Venkateswara Reddy in India**;
  Durgareddy only helps. Never create store/production accounts in
  Durgareddy's name.
- Never commit secrets: Firebase config files, keystore, passwords,
  tokens, service-account JSON. They are gitignored — keep it that way.
- Branch: `fix/p0-completion` for all P0 work. Merge to `main` only
  after real-phone test + Durgareddy's approval. No separate branches,
  no PRs unless he asks.
- Quality bar: WhatsApp-level user experience and working reliability —
  small scope, flawless core, honest states (never fake "Sent"/"Online").
- Backend (free, testing): https://reach-backend-1b66.onrender.com
  (Singapore, branch `fix/p0-completion`, free DB expires Jan 31, 2027).
  Support email: reach.support9533@gmail.com.
- Working style: one step at a time, short plain-language updates,
  no long reports.
