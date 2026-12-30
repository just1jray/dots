# Global Claude Code Settings

## Git Workflow

- Never commit directly to the default branch. Create a feature branch first, then open a PR with `gh pr create`.
- For GitHub URLs, use gh CLI instead of web scraping

## Development Tool Standards

### Python Development

**Version Management (pyenv):**
- pyenv is available for managing Python versions
- Check available versions: `pyenv versions`
- Set local version for project: `pyenv local <version>`
- Install new version: `pyenv install <version>`

**Virtual Environments (required):**
- **Always use virtual environments** - Never run Python commands directly in the system environment
- Create a venv if one doesn't exist: `python3 -m venv venv`
- Activation does not carry between shell commands, so call the venv directly: `venv/bin/python` to run, `venv/bin/pip install <package>` to install

### Shell / Environment

- The Bash tool inherits `.zshrc` aliases through a shell snapshot, so `cd` may be zoxide's (`__zoxide_z`) — use `builtin cd` or absolute paths when exact directory changes matter
- Bun is at `~/.bun/bin/bun`

### Node.js Development

- **Prefer Bun over npm/npx** - Bun is available and faster for most JavaScript tasks
  - Run scripts: `bun run <script>`
  - Install packages: `bun install` or `bun add <package>`
  - Execute packages: `bunx <package>` (instead of npx)
  - Run TypeScript directly: `bun <file.ts>`

- **Node version** - use the `node` already on PATH. nvm is not installed on every machine, so check for `~/.nvm` before using it
