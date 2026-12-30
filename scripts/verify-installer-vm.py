#!/usr/bin/env python3
"""End-to-end UEFI Secure Boot + TPM2 + NVMe VM test for the amarna installer ISO.

Boots the built custom NixOS ISO in QEMU with OVMF (Setup Mode + populated dbx),
swtpm (TPM 2.0), a virtual NVMe drive (/dev/nvme0n1), and a virtual exFAT USB
drive (/dev/sda1), then runs:

  1. Live ISO checks (Linux 7.3+, nouveau blacklisted, sshd + fleet keys,
     avahi, NetworkManager, exFAT mount, preinstalled `provision`).
  2. `provision install --fresh amarna` against the virtual
     NVMe (nvme format, disko LUKS2+Btrfs, nixos-install from host harmonia,
     recovery key, userborn, passwd).
  3. Reboot from virtual NVMe through Lanzaboote key generation and
     systemd-boot Secure Boot auto-enrollment into SecureBoot=1, SetupMode=0.
  4. `provision finish` (`sbctl verify` + TPM2 PCR 7+15=0 enrollment behind a PIN).
  5. Final reboot unlocked purely with the TPM2 PIN.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

import pexpect

LUKS_PASS = "vm-test-luks-passphrase"
LOGIN_PASS = "vm-test-login-pass"
TPM_PIN = "654321"
ROOT_PROMPT = "VM_ROOT# "
USER_PROMPT = "VM_USER$ "
KERNEL_MIN_CHECK = 'printf "7.3\\n%s\\n" "$(uname -r)" | sort -VC'

PASS_PROMPT_RE = re.compile(r"Please enter passphrase[^:]*:")
PIN_PROMPT_RE = re.compile(r"Please enter (?:TPM2 |LUKS2 token )?PIN[^:]*:")
SUDO_PASS_RE = re.compile(r"(?:\[sudo[^\]]*\] )?[Pp]assword[^:]*:")


def log(msg: str) -> None:
    print(f"\n==> [verify-vm] {msg}", flush=True)


def run_host(cmd: list[str], *, input_text: str | None = None) -> None:
    log("host: " + " ".join(cmd))
    subprocess.run(cmd, check=True, input=input_text, text=True if input_text else None)


def make_exfat_usb(path: Path) -> None:
    """Create a 64 MiB GPT disk with a single exFAT partition (mirrors Ventoy)."""
    part_img = path.with_suffix(".part")
    run_host(["truncate", "-s", "64M", str(path)])
    run_host(
        ["sfdisk", str(path)],
        input_text="label: gpt\nstart=2048, size=122880, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7\n",
    )
    run_host(["truncate", "-s", str(122880 * 512), str(part_img)])
    run_host(["mkfs.exfat", "-L", "VENTOY", str(part_img)])
    run_host(
        [
            "dd",
            f"if={part_img}",
            f"of={path}",
            "bs=512",
            "seek=2048",
            "conv=notrunc",
            "status=none",
        ]
    )
    part_img.unlink()


def prepare_setup_mode_vars(ovmf_vars_src: Path, dest: Path) -> None:
    """Copy OVMF_VARS.fd in Setup Mode (no PK) with a non-empty dbx entry."""
    run_host(
        [
            "virt-fw-vars",
            "-i",
            str(ovmf_vars_src),
            "-o",
            str(dest),
            "--add-dbx-hash",
            "77fa9abd-0359-4d32-bd60-28f4e78f784b",
            "0000000000000000000000000000000000000000000000000000000000000000",
        ]
    )


def stop_proc(proc: subprocess.Popen[bytes] | None) -> None:
    if proc is None:
        return
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


def start_swtpm(tpm_dir: Path) -> tuple[subprocess.Popen[bytes], Path]:
    tpm_dir.mkdir(parents=True, exist_ok=True)
    sock = tpm_dir / "swtpm-sock"
    if sock.exists():
        sock.unlink()
    proc = subprocess.Popen(
        [
            "swtpm",
            "socket",
            "--tpm2",
            "--tpmstate",
            f"dir={tpm_dir}",
            "--ctrl",
            f"type=unixio,path={sock}",
            "--log",
            "level=1",
        ]
    )
    for _ in range(50):
        if sock.exists():
            return proc, sock
        time.sleep(0.1)
    proc.terminate()
    raise RuntimeError(f"swtpm socket did not appear at {sock}")


def start_harmonia(work: Path, secret_key: Path, port: int) -> subprocess.Popen[bytes]:
    cfg = work / "harmonia.toml"
    cfg.write_text(f'bind = "127.0.0.1:{port}"\npriority = 10\n', encoding="utf-8")
    env = os.environ.copy()
    env["CONFIG_FILE"] = str(cfg)
    env["SIGN_KEY_PATHS"] = str(secret_key)
    proc = subprocess.Popen(["harmonia-cache"], env=env)
    url = f"http://127.0.0.1:{port}/nix-cache-info"
    for _ in range(50):
        try:
            with urllib.request.urlopen(url, timeout=1) as resp:
                if resp.status == 200:
                    return proc
        except OSError:
            time.sleep(0.1)
    proc.terminate()
    raise RuntimeError(f"harmonia-cache did not become ready at {url}")


def spawn_qemu(
    *,
    ovmf_code: Path,
    ovmf_vars: Path,
    tpm_sock: Path,
    nvme_img: Path,
    shares: dict[str, Path],
    iso: Path | None = None,
    usb_img: Path | None = None,
    kvm: bool = True,
) -> pexpect.spawn:
    cmd = [
        "qemu-system-x86_64",
        "-machine",
        "q35,smm=on,accel=kvm" if kvm else "q35,smm=on",
        "-cpu",
        "host" if kvm else "max",
        "-smp",
        "4",
        "-m",
        "6144",
        "-nographic",
        "-global",
        "driver=cfi.pflash01,property=secure,value=on",
        "-drive",
        f"if=pflash,format=raw,unit=0,file={ovmf_code},readonly=on",
        "-drive",
        f"if=pflash,format=raw,unit=1,file={ovmf_vars}",
        "-chardev",
        f"socket,id=chrtpm,path={tpm_sock}",
        "-tpmdev",
        "emulator,id=tpm0,chardev=chrtpm",
        "-device",
        "tpm-tis,tpmdev=tpm0",
        "-device",
        "nvme,id=nvme-ctrl0,serial=AMARNAVM",
        "-drive",
        f"file={nvme_img},if=none,id=nvme0,format=qcow2",
        "-device",
        f"nvme-ns,drive=nvme0,bus=nvme-ctrl0,nsid=1,bootindex={2 if iso else 1}",
        "-netdev",
        "user,id=net0",
        "-device",
        "virtio-net-pci,netdev=net0",
    ]
    if iso is not None:
        cmd += [
            "-drive",
            f"file={iso},if=none,id=cd0,media=cdrom,readonly=on",
            "-device",
            "ide-cd,drive=cd0,bootindex=1",
        ]
    if usb_img is not None:
        cmd += [
            "-device",
            "qemu-xhci",
            "-drive",
            f"file={usb_img},if=none,id=usb0,format=raw",
            "-device",
            "usb-storage,drive=usb0",
        ]
    for tag, host_path in shares.items():
        cmd += [
            "-virtfs",
            f"local,path={host_path},mount_tag={tag},security_model=none,readonly=on",
        ]

    log("qemu: " + " ".join(cmd))
    child = pexpect.spawn(cmd[0], cmd[1:], encoding="utf-8", codec_errors="replace", timeout=300)
    child.logfile_read = sys.stdout
    return child


def shell_run(child: pexpect.spawn, prompt: str, cmd: str, *, timeout: int = 120) -> str:
    """Run a shell command and assert exit code 0."""
    child.sendline(f"{cmd}; printf '__RC=%d__\\n' $?")
    child.expect(r"__RC=(\d+)__", timeout=timeout)
    rc = int(child.match.group(1))
    out = child.before
    child.expect_exact(prompt, timeout=30)
    if rc != 0:
        raise RuntimeError(f"command failed (rc={rc}): {cmd}\noutput:\n{out}")
    return out


def sudo_run(child: pexpect.spawn, cmd: str, *, timeout: int = 120) -> str:
    """Run a sudo command (handling sudo-rs password fallback) and assert exit code 0."""
    child.sendline(f"sudo {cmd}; printf '__RC=%d__\\n' $?")
    while True:
        idx = child.expect([SUDO_PASS_RE, r"__RC=(\d+)__"], timeout=timeout)
        if idx == 0:
            child.sendline(LOGIN_PASS)
        else:
            rc = int(child.match.group(1))
            out = child.before
            child.expect_exact(USER_PROMPT, timeout=30)
            if rc != 0:
                raise RuntimeError(f"sudo command failed (rc={rc}): {cmd}\noutput:\n{out}")
            return out


def login_admin(child: pexpect.spawn) -> None:
    """Log in as admin, confirm custom Zsh starts, then switch to clean bash."""
    child.sendline("admin")
    child.expect(r"Password:", timeout=30)
    child.sendline(LOGIN_PASS)
    # Confirm configured Zsh login shell starts cleanly, then exec plain bash so
    # prompt hooks and syntax-highlighting escapes cannot disturb pexpect.
    child.expect("❯", timeout=60)
    child.sendline("exec bash --norc --noprofile")
    time.sleep(0.5)
    child.sendline(f"export PS1='{USER_PROMPT}'")
    child.expect_exact(USER_PROMPT, timeout=15)
    child.expect_exact(USER_PROMPT, timeout=15)


def phase1_iso_install(
    *,
    iso: Path,
    ovmf_code: Path,
    ovmf_vars: Path,
    tpm_sock: Path,
    nvme_img: Path,
    usb_img: Path,
    shares: dict[str, Path],
    kvm: bool,
) -> None:
    log("Phase 1: booting custom installer ISO and running provision install --fresh")
    child = spawn_qemu(
        ovmf_code=ovmf_code,
        ovmf_vars=ovmf_vars,
        tpm_sock=tpm_sock,
        nvme_img=nvme_img,
        usb_img=usb_img,
        iso=iso,
        shares=shares,
        kvm=kvm,
    )
    try:
        child.expect(r"nixos@amarna-installer:[^\]]*\]\$", timeout=240)
        child.sendline("sudo -i")
        child.expect(r"root@amarna-installer:[^\]]*\]#", timeout=30)
        child.sendline(f"export PS1='{ROOT_PROMPT}'")
        child.expect_exact(ROOT_PROMPT, timeout=15)
        child.expect_exact(ROOT_PROMPT, timeout=15)

        # Verify custom ISO kernel, hardware safeguards, services, and exFAT USB mount.
        shell_run(child, ROOT_PROMPT, KERNEL_MIN_CHECK)
        shell_run(child, ROOT_PROMPT, "grep -q 'modprobe.blacklist=nouveau' /proc/cmdline")
        shell_run(child, ROOT_PROMPT, "! lsmod | grep -q '^nouveau '")
        shell_run(
            child,
            ROOT_PROMPT,
            'test "$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c | tr -d " ")" = 1',
        )
        shell_run(child, ROOT_PROMPT, "ls /sys/firmware/efi/efivars/dbx-* >/dev/null")
        shell_run(child, ROOT_PROMPT, "test -e /dev/tpmrm0 && test -b /dev/nvme0n1")
        shell_run(child, ROOT_PROMPT, "systemctl is-active --quiet sshd")
        shell_run(child, ROOT_PROMPT, "grep -q 'fleet-ssh' /etc/ssh/authorized_keys.d/root")
        shell_run(child, ROOT_PROMPT, "grep -q 'yubikey-35904923' /etc/ssh/authorized_keys.d/root")
        shell_run(child, ROOT_PROMPT, "systemctl is-active --quiet avahi-daemon")
        shell_run(child, ROOT_PROMPT, "systemctl is-active --quiet NetworkManager")
        shell_run(child, ROOT_PROMPT, "command -v provision")
        shell_run(child, ROOT_PROMPT, "mkdir -p /media/usb && mount -o ro /dev/sda1 /media/usb")

        # Verify host harmonia binary cache is reachable via QEMU user-net gateway.
        shell_run(child, ROOT_PROMPT, "curl -sf http://10.0.2.2:5000/nix-cache-info >/dev/null")

        # Mount wrapper flake and repo over 9p at the same paths used on the host.
        shell_run(
            child,
            ROOT_PROMPT,
            "mkdir -p /tmp/vm-flake /tmp/repo && "
            "mount -t 9p -o trans=virtio,version=9p2000.L vmflake /tmp/vm-flake && "
            "mount -t 9p -o trans=virtio,version=9p2000.L repo /tmp/repo",
        )

        # Drive `provision install --fresh` end-to-end.
        child.sendline("FLAKE=/tmp/vm-flake provision install --fresh amarna")
        child.expect(r"Type the host name to continue:", timeout=120)
        child.sendline("amarna")
        child.expect(r"LUKS passphrase \(the fallback for every other unlock\):", timeout=30)
        child.sendline(LUKS_PASS)
        child.expect(r"Again:", timeout=30)
        child.sendline(LUKS_PASS)

        # Wait through nvme format, disko, and nixos-install.
        child.expect(r"Enroll a YubiKey for disk unlock\?[^\n]*:", timeout=600)
        child.sendline("n")
        child.expect(r"Press Enter once the recovery key is recorded\.", timeout=60)
        child.sendline("")
        child.expect(r"New password:", timeout=120)
        child.sendline(LOGIN_PASS)
        child.expect(r"Retype new password:", timeout=30)
        child.sendline(LOGIN_PASS)
        child.expect(r"Installed\. Remove the USB drive and reboot\.", timeout=60)
        child.expect_exact(ROOT_PROMPT, timeout=30)

        child.sendline("poweroff")
        child.expect(pexpect.EOF, timeout=120)
    finally:
        if child.isalive():
            child.terminate(force=True)


def phase2_secure_boot_and_tpm(
    *,
    ovmf_code: Path,
    ovmf_vars: Path,
    tpm_sock: Path,
    nvme_img: Path,
    shares: dict[str, Path],
    kvm: bool,
) -> None:
    log("Phase 2: booting installed NVMe through Lanzaboote Secure Boot enrollment + provision finish")
    child = spawn_qemu(
        ovmf_code=ovmf_code,
        ovmf_vars=ovmf_vars,
        tpm_sock=tpm_sock,
        nvme_img=nvme_img,
        shares=shares,
        kvm=kvm,
    )
    try:
        # Boot 1 (Setup Mode): unlock LUKS so Lanzaboote generates keys under
        # /var/lib/sbctl and triggers autoReboot; systemd-boot then enrolls keys
        # into OVMF NVRAM and reboots into Secure Boot User Mode.
        log("Waiting for Boot 1 LUKS passphrase prompt (Setup Mode)")
        child.expect(PASS_PROMPT_RE, timeout=240)
        child.sendline(LUKS_PASS)

        # Explicitly wait for the post-auto-reboot LUKS passphrase prompt so a
        # transient Boot 1 login prompt right before SuccessAction=reboot cannot
        # race our login sequence.
        log("Waiting for Lanzaboote keygen, auto-reboot, and Secure Boot key enrollment...")
        child.expect(PASS_PROMPT_RE, timeout=300)
        child.sendline(LUKS_PASS)

        # Handle an optional extra firmware reboot if systemd-boot reset once more.
        for _ in range(2):
            idx = child.expect([PASS_PROMPT_RE, r"amarna login:"], timeout=240)
            if idx == 0:
                child.sendline(LUKS_PASS)
            else:
                break
        else:
            raise RuntimeError("did not reach amarna login prompt after Secure Boot enrollment")

        login_admin(child)

        # Verify Secure Boot enforcement, kernel, Btrfs subvolumes, and user tools.
        out = shell_run(
            child,
            USER_PROMPT,
            'printf "SB=%s SM=%s\\n" '
            '"$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c | tr -d " ")" '
            '"$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c | tr -d " ")"',
        )
        if "SB=1 SM=0" not in out:
            raise RuntimeError(f"expected SecureBoot=1 and SetupMode=0, got:\n{out}")

        shell_run(child, USER_PROMPT, KERNEL_MIN_CHECK)
        shell_run(child, USER_PROMPT, "findmnt -no FSTYPE / /home /nix /var/log | grep -vx btrfs && exit 1 || true")
        shell_run(child, USER_PROMPT, "command -v zsh fnox nh omp git nvim age tern >/dev/null")

        # Mount wrapper flake and repo over 9p (also verifies sudo-rs password fallback).
        sudo_run(
            child,
            "sh -c 'mkdir -p /tmp/vm-flake /tmp/repo && "
            "mount -t 9p -o trans=virtio,version=9p2000.L vmflake /tmp/vm-flake && "
            "mount -t 9p -o trans=virtio,version=9p2000.L repo /tmp/repo'",
        )

        # Verify every EFI binary on /boot is signed by Lanzaboote.
        sudo_run(child, "sbctl verify")

        # Run `provision finish` to seal TPM2 PCR 7 + PCR 15 = 0 behind TPM_PIN.
        child.sendline("FLAKE=/tmp/vm-flake provision finish")
        while True:
            idx = child.expect(
                [
                    SUDO_PASS_RE,
                    r"Please enter current passphrase[^:]*:",
                    r"Please enter TPM2 PIN:",
                    r"Please enter TPM2 PIN \(repeat\):",
                    r"Done: from the next boot the disk unlocks with the TPM PIN\.",
                ],
                timeout=180,
            )
            if idx == 0:
                child.sendline(LOGIN_PASS)
            elif idx == 1:
                child.sendline(LUKS_PASS)
            elif idx in (2, 3):
                child.sendline(TPM_PIN)
            else:
                break
        child.expect_exact(USER_PROMPT, timeout=30)

        # Phase 3: reboot and verify pure TPM2 PIN unlock (never send LUKS_PASS).
        log("Phase 3: rebooting to verify pure TPM2 PIN unlock (PCR 7 + PCR 15 = 0)")
        child.sendline("sudo reboot")
        child.expect(SUDO_PASS_RE, timeout=30)
        child.sendline(LOGIN_PASS)

        child.expect(PIN_PROMPT_RE, timeout=240)
        child.sendline(TPM_PIN)
        child.expect(r"amarna login:", timeout=180)
        login_admin(child)

        out = shell_run(
            child,
            USER_PROMPT,
            'printf "SB=%s SM=%s\\n" '
            '"$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c | tr -d " ")" '
            '"$(od -An -tu1 -j4 -N1 /sys/firmware/efi/efivars/SetupMode-8be4df61-93ca-11d2-aa0d-00e098032b8c | tr -d " ")"',
        )
        if "SB=1 SM=0" not in out:
            raise RuntimeError(f"unexpected Secure Boot state after TPM2 boot: {out}")

        child.sendline("sudo poweroff")
        child.expect(SUDO_PASS_RE, timeout=30)
        child.sendline(LOGIN_PASS)
        child.expect(pexpect.EOF, timeout=120)
        log("PASS: full ISO -> provision install -> Lanzaboote -> provision finish -> TPM2 PIN unlock succeeded!")
    finally:
        if child.isalive():
            child.terminate(force=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--iso", type=Path, required=True)
    parser.add_argument("--ovmf-code", type=Path, required=True)
    parser.add_argument("--ovmf-vars", type=Path, required=True)
    parser.add_argument("--cache-secret-key", type=Path, required=True)
    parser.add_argument("--cache-port", type=int, default=5000)
    parser.add_argument("--vm-flake-dir", type=Path, required=True)
    parser.add_argument("--repo-dir", type=Path, required=True)
    parser.add_argument("--no-kvm", action="store_true")
    args = parser.parse_args()

    kvm = (not args.no_kvm) and os.path.exists("/dev/kvm") and os.access("/dev/kvm", os.R_OK | os.W_OK)
    log(f"virtualization acceleration: {'KVM' if kvm else 'TCG (no /dev/kvm)'}")

    work = Path(tempfile.mkdtemp(prefix="amarna-vm-"))
    swtpm_proc: subprocess.Popen[bytes] | None = None
    serve_proc: subprocess.Popen[bytes] | None = None
    try:
        ovmf_vars = work / "OVMF_VARS.fd"
        nvme_img = work / "nvme.qcow2"
        usb_img = work / "usb.img"
        prepare_setup_mode_vars(args.ovmf_vars, ovmf_vars)
        run_host(["qemu-img", "create", "-f", "qcow2", str(nvme_img), "32G"])
        make_exfat_usb(usb_img)
        swtpm_proc, tpm_sock = start_swtpm(work / "tpm")
        serve_proc = start_harmonia(work, args.cache_secret_key, args.cache_port)

        shares = {
            "vmflake": args.vm_flake_dir,
            "repo": args.repo_dir,
        }
        phase1_iso_install(
            iso=args.iso,
            ovmf_code=args.ovmf_code,
            ovmf_vars=ovmf_vars,
            tpm_sock=tpm_sock,
            nvme_img=nvme_img,
            usb_img=usb_img,
            shares=shares,
            kvm=kvm,
        )
        # swtpm exits when the first QEMU instance disconnects; restart it
        # against the same persisted TPM state directory for Phase 2 + 3.
        stop_proc(swtpm_proc)
        swtpm_proc, tpm_sock = start_swtpm(work / "tpm")
        phase2_secure_boot_and_tpm(
            ovmf_code=args.ovmf_code,
            ovmf_vars=ovmf_vars,
            tpm_sock=tpm_sock,
            nvme_img=nvme_img,
            shares=shares,
            kvm=kvm,
        )
        return 0
    finally:
        stop_proc(serve_proc)
        stop_proc(swtpm_proc)
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
