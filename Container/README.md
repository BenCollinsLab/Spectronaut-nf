# Spectronaut Container

This directory contains the files required to build a **Spectronaut Apptainer/Singularity container** (`.sif`) for use with `Spectronaut-nf`.

## Files

```text
Container/
├── README.md
├── build_spectronaut_sif.sh
├── Dockerfile
└── spectronaut.def
```

> **Note:** Proprietary Spectronaut `.deb` installers, `.sif` images, and license files are **not included in this repository** and are excluded via `.gitignore`. Never commit `.deb`, `.sif`, `.tar`, or license files to GitHub.

---

## Option 1 (Recommended on HPC): Automated Build Script

`build_spectronaut_sif.sh` builds a versioned `.sif` image directly on an HPC cluster without requiring root, Docker, or WSL2. It starts from Microsoft's `mcr.microsoft.com/dotnet/aspnet:8.0-jammy` base image (Ubuntu 22.04 + `.NET 8` runtime already built in, avoiding `apt-get` downloads of `.NET`), installs `libgomp1` and `libnuma1` with `apt-get -o APT::Sandbox::User=root`, and unpacks `Spectronaut_<version>.deb` with `tar --no-same-owner --keep-directory-symlink` so builds succeed inside unprivileged Apptainer root-mapped namespaces.

### Usage

```bash
./Container/build_spectronaut_sif.sh <spectronaut_version> [options]
```

For example, to build Spectronaut `21.0.260602.94842`:

```bash
./Container/build_spectronaut_sif.sh 21.0.260602.94842
```

This automatically:
1. Loads the configured Apptainer module (`APPTAINER_MODULE`, default `apps/apptainer/1.5.1`).
2. Derives the major series (`21` → `SN21`) and downloads `Spectronaut_21.0.260602.94842.deb` (or uses a local installer via `--deb /path/to/Spectronaut_<version>.deb`).
3. Builds the container into a version-named directory:
   ```text
   <OUTPUT_BASE_DIR>/21.0.260602.94842/
   ├── spectronaut_21.0.260602.94842.sif
   └── spectronaut_21.0.260602.94842.def
   ```
4. Verifies `dotnet` and `SpectronautCMD.dll` inside the built image.

### Importing a Custom Modification Repository

Pass `--mod-repo <path>` (or set `MOD_REPOSITORY`) to import a custom modification repository after building:

```bash
./Container/build_spectronaut_sif.sh 21.0.260602.94842 \
    --mod-repo /path/to/modRepository
```

This runs:

```bash
apptainer exec \
    --bind "<mod_repo_parent>:<mod_repo_parent>" \
    --bind "$HOME/.config:$HOME/.config" \
    "<sif_path>" \
    dotnet /usr/lib/spectronaut/SpectronautCMD.dll --importModRepository "<mod_repo_path>"
```

> **Note:** Because `.sif` images are read-only at runtime, `--importModRepository` writes into the executing user's `$HOME/.config` (which `Spectronaut-nf` bind-mounts automatically). Other users sharing the same `.sif` image should run `--importModRepository` once under their own account if they need the custom modifications.

### Cluster Configuration & Options

Cluster-specific defaults are grouped at the top of `build_spectronaut_sif.sh` and can be overridden via environment variables or CLI flags:

| Variable / Flag | Default | Purpose |
|---|---|---|
| `APPTAINER_MODULE` / `--module` | `apps/apptainer/1.5.1` | Environment module for Apptainer (`""` if on system `PATH`) |
| `CONTAINER_CMD` | `apptainer` | Runtime binary (`apptainer` or `singularity`) |
| `OUTPUT_BASE_DIR` / `--output-base` | `/opt/apps/sbs_prot_apps/Spectronaut-nf/Container` | Parent directory where `<version>/` folders are created |
| `BUILD_TMP_BASE` | `/tmp` | Fast node-local directory for temporary build extraction |
| `VERIFY_CMD_PREFIX` | `srun -p k2-hipri` | Scheduler prefix for verification (`""` to run locally) |
| `--deb <path>` | *(download via `wget`)* | Use a pre-downloaded local `.deb` installer |
| `--force` | `false` | Overwrite an existing `.sif` for that version |
| `--skip-verify` | `false` | Skip post-build container verification |

Run `./Container/build_spectronaut_sif.sh --help` for the full list of options.

---

## Option 2: Direct Apptainer Build from `spectronaut.def` (Linux / WSL2)

Place the `Spectronaut_*.deb` installer in `Container/` and build directly:

```bash
cd Container
apptainer build --force spectronaut.sif spectronaut.def
```

* **WSL2 note:** On some WSL2 setups, unprivileged builds may fail with `failed to mount binfmt_misc filesystem: invalid argument`; running with `sudo apptainer build --force spectronaut.sif spectronaut.def` works locally.
* **HPC note:** On HPC systems without `/etc/subuid` or `fakeroot`, `spectronaut.def` may fail with `setgroups ... Operation not permitted` / `setegid ... Invalid argument` during `apt-get`. Use **Option 1 (`build_spectronaut_sif.sh`)** or **Option 3 (Docker → Apptainer)** instead.

---

## Option 3: Docker → Apptainer Conversion

If you prefer to build locally with Docker and transfer the image to an HPC:

1. Place `Spectronaut_<version>.deb` in `Container/` and build the Docker image:
   ```bash
   cd Container
   docker build -t spectronaut:<version> .
   ```

2. Test the Docker image:
   ```bash
   docker run --rm spectronaut:<version> dotnet --version
   docker run --rm spectronaut:<version> dotnet /usr/lib/spectronaut/SpectronautCMD.dll
   ```

3. Save the image to a `.tar` archive and transfer it to the HPC:
   ```bash
   docker save -o spectronaut_<version>.tar spectronaut:<version>
   scp spectronaut_<version>.tar <HPC>:/path/to/container/
   ```

4. Convert the archive to an Apptainer `.sif` on the HPC:
   ```bash
   apptainer build --force spectronaut_<version>.sif docker-archive:spectronaut_<version>.tar
   ```
   *(If Docker and Apptainer are on the same machine, you can convert directly with `apptainer build --force spectronaut_<version>.sif docker-daemon:spectronaut:<version>`.)*

---

## Testing the `.sif` Image

```bash
# Check .NET runtime
apptainer exec spectronaut_<version>.sif dotnet --list-runtimes

# Check Spectronaut executable
apptainer exec spectronaut_<version>.sif ls -lh /usr/lib/spectronaut/SpectronautCMD.dll

# Test starting Spectronaut
apptainer exec spectronaut_<version>.sif dotnet /usr/lib/spectronaut/SpectronautCMD.dll
```

Before license activation, the expected output is:

```text
No valid license found!
Activate Spectronaut using 'activate' <serial/licenseFile> command.
```

> **Important:** Always invoke `dotnet /usr/lib/spectronaut/SpectronautCMD.dll` (not `dotnet dotnet /usr/lib/spectronaut/SpectronautCMD.dll`).

---

## Using the Image with `Spectronaut-nf`

Set `image_path` in your `params.yaml` to the built `.sif` file:

```yaml
image_path: "/opt/apps/sbs_prot_apps/Spectronaut-nf/Container/<version>/spectronaut_<version>.sif"
license: "/path/to/your/license.txt"
```

Do **not** bake your Spectronaut license into the container image; supply it at runtime via `params.yaml`.
