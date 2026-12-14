# Backing up and restoring the KI development VM

Because the KI VM is deleted during the weekly Monday wipe, `./backupKIVM.sh` backs up your work, configs, and AI conversation history from the VM to your laptop over SSH using `rsync`, and restores them onto a newly created VM.

## Quick start

```bash
# Preview what will be backed up (makes no changes)
./backupKIVM.sh --dry-run

# Run a backup (default destination: ~/kivm_backup)
./backupKIVM.sh

# Inspect which top-level folders on the VM are included vs excluded
./backupKIVM.sh --inspect
```

After a Monday wipe (once `./startKIVM.sh` finishes creating and provisioning the new VM):

```bash
# Preview what will be restored
./backupKIVM.sh --restore --dry-run

# Restore your files, configs, and conversation history onto the new VM
./backupKIVM.sh --restore
```

## How continuous conversation history works

`./backupKIVM.sh` writes into `~/kivm_backup/current/` **without `--delete`**:

- Files and conversation logs from previous VMs stay in `~/kivm_backup/current/` even after a VM wipe.
- Whenever a file in `current/` is overwritten by a newer copy from the VM, `rsync` moves the previous version into `~/kivm_backup/_replaced/<timestamp>/` first. Even if you accidentally run a backup against a brand-new VM before restoring, previous single-file state (such as `~/.bash_history`, `settings.json`, or `state.vscdb`) is preserved in `_replaced/`.
- Restoring onto each new Monday VM (`./backupKIVM.sh --restore`) brings your full history and workspace back so your sessions continue across wipes.

## What is backed up

Filter rules are defined in [backup-filters.rsync](../backup-filters.rsync):

- **Included in full (no sub-excludes)**:
  - `~/.claude/` and `~/.claude.json`
  - `~/.copilot/`
  - `~/.gemini/`
  - `~/.local/share/code-server/User/`
- **Included with standard excludes**:
  - All non-hidden files and directories in `$HOME` (including `.git/` and `.agents/` inside project directories; excluding `/user_setup.log`, `/snap/`, and reproducible caches/envs like `.pixi/`, `node_modules/`, `.venv/`, `__pycache__/`, `.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`, `.cache/`)
  - `~/.config/` (excluding `~/.config/ki/`, `~/.config/code-server/config.yaml`, and GUI/browser caches)
  - Personal dotfiles: `~/.gitconfig`, `~/.tmux.conf`, `~/.bashrc`, `~/.bash_aliases`, `~/.bash_profile`, `~/.profile`, `~/.inputrc`, `~/.bash_history`, `~/.vimrc`
- **Excluded (reinstalled by `main.sh` or disposable)**:
  - `~/.pixi/`, `~/.npm-global/`, `~/.npm/`, `~/.cache/`, `~/.local/` outside `code-server/User/` (e.g. `~/.local/bin/`, `~/.local/share/claude/`, `~/.local/share/code-server/extensions/`), `~/.setup_done`, and all other un-allowlisted top-level dotfiles.

## Customizing rules or paths

- **Personal filter overrides**: Create `~/.config/ki_backup_filters.rsync` on your laptop. It is merged *before* `backup-filters.rsync`, so rules there take precedence (for example `+ /.jupyter/***` to include another dotfolder, or `- /large_scratch/` to skip a directory).
- **Backup directory**: Pass `--dest /path/to/dir` or set `KI_BACKUP_DIR`.
- **Security**: `backupKIVM.sh` uses the same hardened SSH options as `startKIVM.sh` (`-F /dev/null`, no agent/X11 forwarding, strict host-key checking) and runs `rsync` with `--safe-links --no-devices --no-specials --chmod=ugo-s` into a mode `700` directory isolated from your laptop's `$HOME`.
