# AGENTS.md

Working rules for agents in this repository. `CLAUDE.md` imports this file; edit this one.

- **Temporary files** (notes, logs, screenshots, scratch checkouts, build output of experiments)
  go in `tmp/`, which git ignores.
- **disky is an external tool.** The app runs the installed `disky` binary and reads its JSON
  (`--format json`); it does not vendor or fork disky's code.
- **Nothing destructive without the person.** Any cleanup the app starts is shown first (dry-run)
  and runs only after an explicit confirmation.
- **Repositories.** Development and the full history live in the private GitLab repository
  (`origin`). GitHub (`tapyard/disky-bar`) receives release slices only: one commit per version
  built from the tree, never the GitLab history.
