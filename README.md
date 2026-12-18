![OracleAPEX-Autopatch](OracleAPEX-Autopatch.png)

# OracleAPEX-Autopatch

**Oracle APEX – AutoUpgrade download and patch script**

A Bash script for **Oracle Linux 8, 9 and 10** that uses **Oracle AutoUpgrade (download mode)** to fetch the latest Oracle APEX and the latest APEX patch bundle from My Oracle Support (MOS). It installs the APEX patch into a PDB **only after you confirm it**.

`apex_db_autoupgrade.sh` runs on the **database server**. It:

- downloads the full APEX package and the latest APEX patch;
- shows the APEX version and last patch of every PDB;
- asks before installing the patch into the PDB you choose.

> APEX static files are expected to be served from the **Oracle CDN**, so the script does not copy any `images` directory.

---

## Contents

- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Installation](#installation)
- [One-time setup: MOS keystore](#one-time-setup-mos-keystore)
- [Usage](#usage)
- [Configuration](#configuration)
- [Files and directories](#files-and-directories)
- [Troubleshooting](#troubleshooting)
- [Security](#security)
- [Credits](#credits)
- [Disclaimer](#disclaimer)

---

## How it works

The script writes a small AutoUpgrade config file and runs AutoUpgrade in download mode:

```ini
global.global_log_dir=/home/oracle/autoupgrade/logs
global.keystore=/home/oracle/autoupgrade/keystore
global.download_folder=/home/oracle/patches

download1.patch=APEXPATCH:26.2,APEX
```

```bash
java -jar autoupgrade.jar -config download.cfg -mode download
```

| Keyword | Downloads |
|---|---|
| `APEXPATCH:<release>` | Latest patch bundle for that APEX release (e.g. `APEXPATCH:26.2`) |
| `APEX` | Latest full APEX package (`apex-latest.zip`) |

AutoUpgrade only **downloads**. The script then installs the APEX patch itself with `catpatch.sql`, after you confirm.

---

## Requirements

- Oracle Linux 8, 9 or 10, or another RHEL-compatible Linux (developed on Oracle Linux 10)
- Oracle Database in multitenant mode (CDB with PDBs); non-CDB databases are not supported
- OS user `oracle`. **Do not run as root**: the script refuses to.
- Java (system Java or `JAVA_HOME`)
- `curl`, `unzip`
- Internet access to `download.oracle.com` and MOS
- A My Oracle Support account allowed to download APEX
- `ORACLE_HOME` / `ORACLE_SID` set (`. oraenv`) and `sqlplus / as sysdba` working

Install the prerequisites as root:

```bash
sudo dnf install -y java-21-openjdk-headless unzip curl
```

If your release has no Java 21 package, install another JDK and set `JAVA_HOME`.

---

## Installation

As `oracle`:

```bash
git clone https://github.com/Saeed-Hassanpour/OracleAPEX-Autopatch.git
cd OracleAPEX-Autopatch
chmod +x apex_db_autoupgrade.sh
```

---

## One-time setup: MOS keystore

Run once on the database server, as the same user that will run the script later:

```bash
./apex_db_autoupgrade.sh setup
```

Setup downloads the latest `autoupgrade.jar` and opens the AutoUpgrade credential console:

1. Set a **keystore password**. This is **not** your MOS password; use 16 characters or more.
2. At the `MOS>` prompt:
   ```
   MOS> add -user <your MOS e-mail>      # enter your MOS password twice
   MOS> list                             # must report MOS + OUA connection successful
   MOS> exit
   ```
3. Save the keystore? → **YES**
4. Auto-login? → **YES** (required, so later runs don't ask for a password)

The result:

```
/home/oracle/autoupgrade/keystore/
├── cwallet.sso       # auto-login wallet
└── ewallet.p12       # encrypted keystore
```

The script sets the files to `chmod 600`.

---

## Usage

```bash
. oraenv
./apex_db_autoupgrade.sh run
```

What happens:

1. **Detects the installed APEX release** from `CDB_REGISTRY` across all open containers (e.g. `26.2`). Set it yourself with `APEX_RELEASE=26.2` if needed.
2. **Downloads** `apex-latest.zip` and the latest patch bundle `p<patch>_<release>_Generic.zip`.
3. **Reads the patch version** from `images/apex_version.js` in the patch zip (fallback: the README).
4. **Shows the current status of every PDB:**

   ```
   [INFO ] Downloaded APEX patch : 40040466 for APEX 26.2
   [ OK  ] Patch version        : 26.2.3   (from images/apex_version.js)
   ------------------------------------------------------------------------
   [INFO ] Current APEX status per PDB (downloaded bundle: 26.2.3)
     CONTAINER        OPEN_MODE   APEX       STATUS   LAST_PATCH   PATCH_INSTALLED      STATE
     ---------------- ----------- ---------- -------- ------------ -------------------- ---------------
     CDB$ROOT         READ WRITE  -          -        -            -                    NO APEX
     DEV_PDB          READ WRITE  26.2.1     VALID    40040466/1   2026-11-05 11:19:59  PATCH AVAILABLE
     TEST_PDB         READ WRITE  26.2.1     VALID    40040466/1   2026-11-05 11:19:59  PATCH AVAILABLE
   ```

   | STATE | Meaning |
   |---|---|
   | `PATCH AVAILABLE` | PDB is older than the downloaded bundle |
   | `UP-TO-DATE` | PDB already has the bundle version |
   | `NEWER THAN BUNDLE` | PDB is newer than the downloaded bundle |
   | `OTHER RELEASE` | PDB runs a different APEX release; this patch does not apply |
   | `NO APEX` | APEX not installed |
   | `NOT OPEN RW` | PDB not open READ WRITE |

5. **Asks for confirmation:**
   ```
   Can I install the latest Oracle APEX patch 40040466 (26.2.3)? [yes/no]:
   ```
6. **Asks for the PDB** and checks it:
   - the PDB must exist and be open READ WRITE;
   - its APEX release must match the patch;
   - if the patch number is already in `APEX_PATCHES`, it shows when it was installed and asks again. APEX reuses the same patch number for newer bundles of a release, so re-applying is correct when the downloaded bundle is newer.
7. **Final confirmation**, then:
   ```sql
   sqlplus / as sysdba
   alter session set container = "<PDB>";
   @catpatch.sql            -- @catpatch_con.sql if you choose CDB$ROOT
   ```
8. **Checks the result** (`DBA_REGISTRY`, `APEX_RELEASE`, `APEX_PATCHES`), lists any `ORA-`/`PLS-`/`SP2-` errors from the spool file, shows the status table again, and offers to patch another PDB.

> **Recommended:** stop ORDS (or block APEX access) while the patch runs.

After patching with the CDN, check the image prefix:

```sql
select apex_instance_admin.get_parameter('IMAGE_PREFIX') from dual;
```

---

## Configuration

Set these environment variables before running. Use the same values for `setup` and `run`.

| Variable | Default | Description |
|---|---|---|
| `AU_BASE` | `/home/oracle/autoupgrade` | `autoupgrade.jar`, keystore, logs, generated configs |
| `AU_DOWNLOAD_DIR` | `/home/oracle/patches` | Download folder |
| `APEX_RELEASE` | `auto` | APEX release to patch, e.g. `26.2` |
| `JAVA_HOME` | system `java` | Java to use |
| `ORACLE_HOME`, `ORACLE_SID` | from `. oraenv` | Target CDB |

Example with an Oracle base of `/opt/oracle`:

```bash
export AU_BASE=/opt/oracle/autoupgrade AU_DOWNLOAD_DIR=/opt/oracle/patches
```

Commands:

| Command | Description |
|---|---|
| `setup` | Download `autoupgrade.jar` and create the MOS keystore |
| `run` | Download APEX and the patch, then prompt to install |
| `version` | Show the AutoUpgrade version |

---

## Files and directories

```
$AU_BASE/                              (/home/oracle/autoupgrade)
├── autoupgrade.jar
├── keystore/                          MOS credentials (chmod 700 / 600)
├── cfg/
│   ├── keystore.cfg
│   └── download_apex.cfg
└── logs/
    ├── apex_db_<timestamp>.log        full run log
    ├── au_download_*.out              AutoUpgrade output
    └── apex_patch_<nr>_<PDB>_<ts>.log catpatch.sql spool

$AU_DOWNLOAD_DIR/                      (/home/oracle/patches)
├── apex-latest.zip
├── p<patch>_<release>_Generic.zip
└── stage/<patch>/                     extracted patch
```

---

## Troubleshooting

| Problem | Fix |
|---|---|
| `Do not run as root` | Run as `oracle`. Only `dnf install` needs root. |
| `No auto-login keystore` | Run `setup`; answer **YES** to auto-login. |
| Download fails with an authentication error | Rerun `setup`; `list` must report a successful connection before `exit`. |
| Download fails after an AutoUpgrade update | `chmod 600 $AU_BASE/keystore/*` |
| `ORACLE_HOME not set` | `. oraenv` and enter your SID. |
| `Patch … is already registered` | APEX reuses patch numbers. Re-apply only if the downloaded bundle is newer (see the status table). |
| `Patch version: unknown` | The zip has no `images/apex_version.js` and no version in the README. The patch can still be installed; check the README by hand. |
| `PDB … has APEX x.y` | The patch only fits its own APEX release. Upgrade APEX with `apex-latest.zip` first. |

Logs are in `$AU_BASE/logs`.

---

## Security

- **Never commit the keystore, logs or downloads.** Suggested `.gitignore`:
  ```gitignore
  keystore/
  logs/
  cfg/
  patches/
  *.jar
  *.zip
  *.sso
  *.p12
  ```
- Your MOS password is stored only in the encrypted AutoUpgrade keystore on your server. The script never read or print it.
- The keystore directory is `700` and its files are `600`, readable by the owner only.

---

## Credits

Based on:

- Mike Dietrich – [AutoUpgrade Patching – From Zero to Hero, Part 1](https://mikedietrichde.com/2026/07/06/autoupgrade-patching-from-zero-to-hero-part-1/)
- Mike Dietrich – [AutoUpgrade Patching – From Zero to Hero, Part 2: MOS credentials](https://mikedietrichde.com/2026/07/07/autoupgrade-patching-from-zero-to-hero-part-2-mos-credentials/)
- Daniel Overby Hansen – [The easiest way to download APEX patches](https://dohdatabase.com/2026/12/14/the-easiest-way-to-download-apex-patches/)

---

## Disclaimer

Not an official Oracle tool. Test in a non-production environment first, read each patch README before installing, and keep a backup. Use at your own risk.
