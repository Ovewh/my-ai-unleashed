# Connecting to the KI development VM

Connect to the MET VPN, then run `./startKIVM.sh` from this repository on your laptop. The script checks the VM and its SSH host key, waits for provisioning to finish, starts the code-server tunnel, and opens an SSH shell.

## First login

A new VM must get a password before it accepts any other SSH session. The password is used for `sudo`, root access and RDP on the VM. `startKIVM.sh` notices when the VM is waiting for it and asks for the password on your laptop (`VM password:` / `Confirm VM password:`). Use at least 8 characters, and not your MET password or any other password you already use. A short or mismatched entry is asked again, so you are not disconnected. The script then sets the password on the VM, checks that `sudo` accepts it, and continues.

If the password cannot be set automatically, the script opens the VM's own first-login prompt; enter the password there. If it still reports that a normal shell is not ready, run `./startKIVM.sh` again from a terminal. Do not recreate the VM just because this one-time step was interrupted.

Until the password is set, `ssh kiwm` (and sftp/sshfs) only shows the VM's first-login prompt, which disconnects you on a password shorter than 8 characters. Use `./startKIVM.sh` for this step.

## Later logins

Run `./startKIVM.sh` again to reconnect. The VM password is not the code-server password: the script prints the code-server URL and its password before opening the shell. Open that URL in your laptop browser while the script is running; the SSH tunnel is local to your laptop.

The generated `kiwm` SSH alias can also open a shell directly if `~/.ssh/config` includes `~/.ssh/config.d/ki.conf`. Use `./startKIVM.sh` when you need the code-server tunnel.

The VM is deleted during the weekly Monday wipe. After a wipe, run the script to create and provision a replacement, verify the displayed host-key fingerprint, and complete first login again. VM files and its login password do not carry over. See [backup.md](backup.md) for backing up and restoring your home directory and AI conversation history with `./backupKIVM.sh`.