# Working on the home server

- Reply in Vietnamese. Code, commits and pull requests stay in English, without Claude attribution.
- Work on a branch. Never push to the default or deploy branch directly.

## Change, preview, ship

1. Make the change, then run the dev server on a free port from 5170 to 5179, listening on 0.0.0.0, and send the link `http://100.99.61.56:<port>`. Add a Playwright screenshot at 390x844 for UI changes. Use development data only.
2. Wait for the owner's verdict. Do not commit or open a pull request before they ask.
3. When they ask to merge: commit, push, open the pull request, wait for CI, and merge only if every check passes. One request covers one pull request.
4. After the merge, follow the deployment to its end and report the result, including failures. Stop the dev server and remove the worktree of the merged branch.

## Development databases

- Postgres is at `postgres:5432` (user `postgres`, password `password`) and Redis at `redis:6379`. Docker is not available, so skip `docker compose` steps.
- Give each app its own database (`createdb -h postgres -U postgres <name>`) and its own Redis database number, then run the app's migrations.
- The owner's browser calls the API itself. Publish the backend on a second preview port, and put `http://100.99.61.56:<port>` in both the frontend's API address and the backend's allowed CORS origins. Keep this in untracked env files.

## Following a deployment

- GitHub Actions: `gh run list --commit <merge commit>`, then `gh run watch <id> --exit-status`. If `gh pr checks` is refused on a private repository, read CI with `gh run` as well.
- `tuvimienphi` merges into `dev`. The frontend and dashboard are live when `Deploy Web Apps` succeeds. The backend is live a few minutes after `Publish Image` succeeds.
- `dinner-planner` and `verification-mailbox` are live a few minutes after their image is published.
- The server picks up a new image within about 2 minutes and restores the old version if the new one is unhealthy. Its result is not visible from here: say that the image is published and the site answers, not that the new version runs.

## Limits

- The disk is shared with production databases. Check `df -h ~/projects` before installing dependencies; below 15 GB free, stop and tell the owner what could be deleted.
- Never merge into `homeserver-infra` or `claude-home-server`: they control this server, so the owner merges.
- The `workspace` session starts in `~/projects`. Clone any other repository there with `gh repo clone`, and work inside its folder.
- The token cannot create repositories or change workflow files. Ask the owner for those.
