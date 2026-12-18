#!/usr/bin/env bash
# =============================================================================
#  apex_db_autoupgrade.sh  -  DATABASE SERVER
#
#  Downloads the latest Oracle APEX (full) and the latest APEX patch with
#  AutoUpgrade (download mode), then asks before installing the patch into
#  a PDB. Static files come from the Oracle CDN, so no images are copied.
#
#  Platform : Oracle Linux 8 / 9 / 10 (bash), run as the "oracle" OS user
#  Database : multitenant only (CDB with PDBs)
#  Based on : Mike Dietrich "AutoUpgrade Patching - Zero to Hero" Part 1 + 2,
#             Daniel Overby Hansen "The easiest way to download APEX patches"
#
#  Usage:
#    ./apex_db_autoupgrade.sh setup    # once: get autoupgrade.jar + MOS keystore
#    ./apex_db_autoupgrade.sh run      # download APEX full + patch, prompt to install
#    ./apex_db_autoupgrade.sh version  # show AutoUpgrade version
#
#  Environment: ORACLE_HOME, ORACLE_SID (". oraenv"), optional AU_BASE,
#               AU_DOWNLOAD_DIR, APEX_RELEASE (e.g. 26.2, default auto-detect),
#               JAVA_HOME
# =============================================================================

umask 022

# ----------------------------- configuration ---------------------------------
AU_BASE="${AU_BASE:-/home/oracle/autoupgrade}"
KEYSTORE_DIR="${AU_BASE}/keystore"
LOG_DIR="${AU_BASE}/logs"
CFG_DIR="${AU_BASE}/cfg"
AU_JAR="${AU_BASE}/autoupgrade.jar"
AU_URL="https://download.oracle.com/otn-pub/otn_software/autoupgrade.jar"

DOWNLOAD_DIR="${AU_DOWNLOAD_DIR:-/home/oracle/patches}"
STAGE_DIR="${DOWNLOAD_DIR}/stage"
APEX_RELEASE="${APEX_RELEASE:-auto}"      # "auto" = detect from the CDB

TS="$(date +%Y%m%d_%H%M%S)"
RUN_LOG="${LOG_DIR}/apex_db_${TS}.log"

# ----------------------------- helpers ---------------------------------------
c_red=$'\e[31m'; c_grn=$'\e[32m'; c_ylw=$'\e[33m'; c_cyn=$'\e[36m'; c_off=$'\e[0m'
[[ -t 1 ]] || { c_red=; c_grn=; c_ylw=; c_cyn=; c_off=; }

log()  { printf '%s [INFO ] %s\n'  "$(date '+%F %T')" "$*"; }
ok()   { printf '%s [ OK  ] %s%s%s\n' "$(date '+%F %T')" "$c_grn" "$*" "$c_off"; }
warn() { printf '%s [WARN ] %s%s%s\n' "$(date '+%F %T')" "$c_ylw" "$*" "$c_off"; }
die()  { printf '%s [ERROR] %s%s%s\n' "$(date '+%F %T')" "$c_red" "$*" "$c_off"; exit 1; }
hr()   { printf '%s\n' "------------------------------------------------------------------------"; }

# confirm "question"  -> returns 0 only on y / yes
confirm() {
    local answer
    while true; do
        # no input (e.g. cron / closed stdin) -> treat as "no"
        read -r -p "${c_cyn}$1 [yes/no]: ${c_off}" answer || { echo; return 1; }
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *)     echo "Please answer yes or no." ;;
        esac
    done
}

start_logging() {
    mkdir -p "$LOG_DIR" || die "Cannot create $LOG_DIR"
    exec > >(tee -a "$RUN_LOG") 2>&1
    log "Run log: $RUN_LOG"
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "'$1' not found. On Oracle Linux 10: sudo dnf install -y $2"; }

pick_java() {
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/java" ]]; then
        JAVA="${JAVA_HOME}/bin/java"
    elif command -v java >/dev/null 2>&1; then
        JAVA="$(command -v java)"
    elif [[ -n "${ORACLE_HOME:-}" && -x "${ORACLE_HOME}/jdk/bin/java" ]]; then
        JAVA="${ORACLE_HOME}/jdk/bin/java"
    else
        die "No Java found. Install with: sudo dnf install -y java-21-openjdk-headless (or set JAVA_HOME)"
    fi
    log "Java: $JAVA ($("$JAVA" -version 2>&1 | head -1))"
}

check_user() {
    [[ "$(id -un)" == "root" ]] && die "Do not run as root. Run as the oracle OS user."
}

prepare_dirs() {
    mkdir -p "$KEYSTORE_DIR" "$LOG_DIR" "$CFG_DIR" "$DOWNLOAD_DIR" "$STAGE_DIR" \
        || die "Cannot create directories under $AU_BASE / $DOWNLOAD_DIR"
    chmod 700 "$KEYSTORE_DIR"
}

# Get / refresh autoupgrade.jar (Part 1: curl from download.oracle.com)
get_autoupgrade() {
    need_cmd curl curl
    log "Fetching latest autoupgrade.jar from $AU_URL"
    if curl -fsSL -o "${AU_JAR}.new" "$AU_URL"; then
        mv -f "${AU_JAR}.new" "$AU_JAR"
        ok "autoupgrade.jar downloaded"
    else
        rm -f "${AU_JAR}.new"
        [[ -f "$AU_JAR" ]] || die "Download of autoupgrade.jar failed and no local copy exists."
        warn "Could not refresh autoupgrade.jar - using existing copy (AutoUpgrade can also auto-refresh itself)."
    fi
    "$JAVA" -jar "$AU_JAR" -version | grep -E 'build\.(version|date)' || true
}

check_keystore() {
    [[ -f "${KEYSTORE_DIR}/cwallet.sso" ]] \
        || die "No auto-login keystore in $KEYSTORE_DIR. Run: $0 setup"
    # AutoUpgrade 26.6+ may require restrictive permissions on keystore files
    chmod 600 "${KEYSTORE_DIR}"/* 2>/dev/null || true
}

# ----------------------------- setup (Part 2) --------------------------------
do_setup() {
    check_user
    pick_java
    prepare_dirs
    get_autoupgrade

    local cfg="${CFG_DIR}/keystore.cfg"
    cat > "$cfg" <<EOF
global.global_log_dir=${LOG_DIR}
global.keystore=${KEYSTORE_DIR}
global.folder=${DOWNLOAD_DIR}
patch1.target_version=19
patch1.patch=AU
EOF
    hr
    cat <<'EOF'
MOS credential keystore setup (from Mike Dietrich, Part 2):

  1. Set a KEYSTORE password (NOT your MOS password, use >= 16 characters)
  2. At the MOS> prompt type :  add -user <your MOS e-mail>
     and enter / re-enter your MOS password
  3. Type :  list      -> should report MOS credentials loaded and
                          connection successful (also OUA)
  4. Type :  exit      -> answer YES to save the keystore
                          answer YES to auto-login (required for unattended runs)
EOF
    hr
    # no tee here: the password prompts need a real terminal
    "$JAVA" -jar "$AU_JAR" -load_password -patch -config "$cfg" \
        || die "AutoUpgrade -load_password failed"
    chmod 600 "${KEYSTORE_DIR}"/* 2>/dev/null || true
    [[ -f "${KEYSTORE_DIR}/cwallet.sso" ]] && ok "Keystore with auto-login created in $KEYSTORE_DIR" \
        || warn "cwallet.sso not found - did you answer YES to auto-login?"
}

# ----------------------------- SQL helpers -----------------------------------
check_db_env() {
    [[ -n "${ORACLE_HOME:-}" && -x "${ORACLE_HOME}/bin/sqlplus" ]] \
        || die "ORACLE_HOME not set or sqlplus missing. Example: . oraenv"
    [[ -n "${ORACLE_SID:-}" ]] || die "ORACLE_SID not set. Example: . oraenv"
    log "ORACLE_HOME=$ORACLE_HOME  ORACLE_SID=$ORACLE_SID"
}

# run_sql "<sql text>"  (connected / as sysdba to CDB$ROOT)
run_sql() {
    "${ORACLE_HOME}/bin/sqlplus" -S -L / as sysdba <<EOF
set heading off feedback off pagesize 0 linesize 400 trimspool on verify off echo off tab off
whenever sqlerror exit failure
$1
exit
EOF
}

# Prints lines: NAME|OPEN_MODE|APEX_VERSION|APEX_STATUS
list_containers() {
    local q
    q=$(cat <<'SQL'
select c.name||'|'||c.open_mode||'|'||nvl(r.version,'-')||'|'||nvl(r.status,'-')
from v$containers c
left join cdb_registry r on r.con_id = c.con_id and r.comp_id = 'APEX'
where c.name <> 'PDB$SEED'
order by c.con_id;
SQL
)
    run_sql "$q" | sed '/^[[:space:]]*$/d'
}

print_containers() {
    printf '  %-20s %-12s %-16s %-10s\n' "CONTAINER" "OPEN_MODE" "APEX_VERSION" "STATUS"
    printf '  %-20s %-12s %-16s %-10s\n' "--------------------" "------------" "----------------" "----------"
    while IFS='|' read -r n m v s; do
        printf '  %-20s %-12s %-16s %-10s\n' "$n" "$m" "$v" "$s"
    done <<< "$CONTAINERS"
}

detect_apex_release() {
    if [[ "$APEX_RELEASE" != "auto" ]]; then
        log "APEX release set manually: $APEX_RELEASE"; return
    fi
    local v
    v="$(awk -F'|' '$3!="-"{print $3}' <<< "$CONTAINERS" | sort -V | tail -1)"
    if [[ -z "$v" ]]; then
        APEX_RELEASE=""
        warn "APEX is not installed in any open container - only the full APEX package will be downloaded."
    else
        APEX_RELEASE="$(cut -d. -f1,2 <<< "$v")"
        log "Detected installed APEX release: $APEX_RELEASE (highest version found: $v)"
    fi
}

# ----------------------------- download --------------------------------------
# run_download <cfg-name> <patch-list>  (Daniel Overby Hansen: download mode)
run_download() {
    local cfg="${CFG_DIR}/$1" out="${LOG_DIR}/au_download_${1%.cfg}_${TS}.out"
    cat > "$cfg" <<EOF
global.global_log_dir=${LOG_DIR}
global.keystore=${KEYSTORE_DIR}
global.download_folder=${DOWNLOAD_DIR}

download1.patch=$2
EOF
    log "AutoUpgrade config: $cfg  ->  download1.patch=$2"
    hr
    "$JAVA" -jar "$AU_JAR" -config "$cfg" -mode download 2>&1 | tee "$out"
    local rc=${PIPESTATUS[0]}
    hr
    [[ $rc -eq 0 ]] || die "AutoUpgrade download failed (rc=$rc). See $out and $LOG_DIR"
    ok "Download finished. Files in $DOWNLOAD_DIR"
}

# Newest APEX patch zip for a release that really contains catpatch.sql
find_apex_patch_zip() {
    local rel_nodot="${1//./}" z
    while read -r z; do
        grep -q 'catpatch\.sql' <<< "$(unzip -l "$z" 2>/dev/null)" && { echo "$z"; return 0; }
    done < <(find "$DOWNLOAD_DIR" -maxdepth 3 -type f -name "p*_${rel_nodot}_Generic.zip" -printf '%T@ %p\n' \
             | sort -rn | cut -d' ' -f2-)
    return 1
}

# Bundle version of the downloaded patch (e.g. 26.2.3):
#   1. images/apex_version.js  ->  var gApexVersion = "26.2.3";
#   2. fallback: highest <release>.<n> found in the README
bundle_version() {
    local v rel_re="${APEX_RELEASE//./\\.}"
    v="$(unzip -p "$1" '*images/apex_version.js' 2>/dev/null \
         | grep -oE 'gApexVersion[[:space:]]*=[[:space:]]*"[0-9.]+"' \
         | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)"
    if [[ -n "$v" ]]; then echo "${v}|images/apex_version.js"; return; fi
    v="$(unzip -p "$1" '*README*' 2>/dev/null | grep -oE "\b${rel_re}\.[0-9]+\b" | sort -V | tail -1)"
    [[ -n "$v" ]] && echo "${v}|README"
}

# Table: current APEX version + last patch per container, compared to the bundle
show_apex_status() {
    local bver="$1" n m v s info lp lv li state
    hr
    log "Current APEX status per PDB (downloaded bundle: ${bver:-version unknown})"
    printf '  %-16s %-11s %-10s %-8s %-12s %-20s %s\n' \
        "CONTAINER" "OPEN_MODE" "APEX" "STATUS" "LAST_PATCH" "PATCH_INSTALLED" "STATE"
    printf '  %-16s %-11s %-10s %-8s %-12s %-20s %s\n' \
        "----------------" "-----------" "----------" "--------" "------------" "--------------------" "---------------"
    while IFS='|' read -r n m v s; do
        lp="-"; li="-"; state="-"
        if [[ "$v" != "-" && "$m" == "READ WRITE" ]]; then
            if info="$(run_sql "alter session set container = \"${n}\";
alter session set nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
select nvl(to_char(max(patch_number) keep (dense_rank last order by installed_on)),'-')||'|'||
       nvl(to_char(max(patch_version) keep (dense_rank last order by installed_on)),'-')||'|'||
       nvl(to_char(max(installed_on)),'-')
  from apex_patches;" 2>/dev/null)"; then
                IFS='|' read -r lp lv li <<< "$(sed '/^[[:space:]]*$/d' <<< "$info" | head -1)"
                [[ "$lp" != "-" ]] && lp="${lp}/${lv}"
            else
                lp="?"; li="?"
            fi
            if [[ "$v" != "${APEX_RELEASE}."* ]]; then
                state="OTHER RELEASE"
            elif [[ -z "$bver" ]]; then
                state="?"
            elif [[ "$v" == "$bver" ]]; then
                state="UP-TO-DATE"
            elif [[ "$(printf '%s\n%s\n' "$v" "$bver" | sort -V | tail -1)" == "$bver" ]]; then
                state="PATCH AVAILABLE"
            else
                state="NEWER THAN BUNDLE"
            fi
        elif [[ "$v" == "-" ]]; then
            state="NO APEX"
        else
            state="NOT OPEN RW"
        fi
        printf '  %-16s %-11s %-10s %-8s %-12s %-20s %s\n' "$n" "$m" "$v" "$s" "${lp:--}" "${li:--}" "$state"
    done <<< "$CONTAINERS"
    hr
}

# ----------------------------- patch install ---------------------------------
install_patch_into() {
    local target="$1" patch_zip="$2" patch_num="$3"
    local pdir spool sql_script n_err

    # fresh extraction
    rm -rf "${STAGE_DIR:?}/${patch_num}"
    mkdir -p "${STAGE_DIR}/${patch_num}"
    unzip -q -o "$patch_zip" -d "${STAGE_DIR}/${patch_num}" || die "unzip failed for $patch_zip"
    pdir="$(dirname "$(find "${STAGE_DIR}/${patch_num}" -name catpatch.sql -print -quit)")"
    [[ -d "$pdir" ]] || die "catpatch.sql not found in $patch_zip"
    log "Patch directory: $pdir"
    [[ -f "$pdir/README.txt" ]] && log "Patch README   : $pdir/README.txt"

    if [[ "$target" == 'CDB$ROOT' ]]; then
        sql_script="catpatch_con.sql"
        [[ -f "$pdir/$sql_script" ]] || die "$sql_script not in patch - cannot patch APEX in CDB\$ROOT."
    else
        sql_script="catpatch.sql"
    fi

    spool="${LOG_DIR}/apex_patch_${patch_num}_${target//\$/}_${TS}.log"
    log "Connecting: sqlplus / as sysdba -> container $target -> @$sql_script"
    log "Spool file: $spool"
    hr
    (
        cd "$pdir" || exit 1
        "${ORACLE_HOME}/bin/sqlplus" -L / as sysdba <<EOF
set echo off termout on
whenever sqlerror continue
spool ${spool}
alter session set container = "${target}";
show con_name
@${sql_script}
spool off
exit
EOF
    )
    hr

    # --- verification --------------------------------------------------------
    log "Verifying APEX in $target"
    "${ORACLE_HOME}/bin/sqlplus" -S -L / as sysdba <<EOF
set heading on feedback off pagesize 100 linesize 200 trimspool on
column comp_id format a8
column version format a20
column status format a10
column version_no format a20
column patch_applied format a10
column installed_on format a25
alter session set container = "${target}";
prompt
prompt === DBA_REGISTRY ===
select comp_id, version, status from dba_registry where comp_id = 'APEX';
prompt === APEX_RELEASE ===
select version_no, patch_applied from apex_release;
prompt === APEX_PATCHES ===
alter session set nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
select patch_number, to_char(patch_version) patch_version, to_char(installed_on) installed_on
  from apex_patches order by installed_on;
exit
EOF

    n_err=$(grep -cE '^(ORA|PLS|SP2)-[0-9]+' "$spool" 2>/dev/null || true)
    if [[ "${n_err:-0}" -gt 0 ]]; then
        warn "$n_err error line(s) in $spool - please review:"
        grep -nE '^(ORA|PLS|SP2)-[0-9]+' "$spool" | head -20
    else
        ok "No ORA-/PLS-/SP2- errors in $spool"
    fi
    # Static files (images) are served from the Oracle CDN - no image copy needed.
}

do_db() {
    check_user
    start_logging
    need_cmd unzip unzip
    pick_java
    prepare_dirs
    check_db_env
    [[ -f "$AU_JAR" ]] || get_autoupgrade
    check_keystore

    log "Reading containers and APEX versions from CDB ($ORACLE_SID)"
    CONTAINERS="$(list_containers)" || die "Cannot query the database. Is it up? ($CONTAINERS)"
    print_containers
    detect_apex_release

    # ---- 1. download ---------------------------------------------------------
    if [[ -n "$APEX_RELEASE" ]]; then
        run_download "download_apex.cfg" "APEXPATCH:${APEX_RELEASE},APEX"
    else
        run_download "download_apex.cfg" "APEX"
    fi
    [[ -f "${DOWNLOAD_DIR}/apex-latest.zip" ]] && ok "APEX full package : ${DOWNLOAD_DIR}/apex-latest.zip"
    [[ -n "$APEX_RELEASE" ]] || { log "Nothing to patch. Done."; exit 0; }

    local patch_zip patch_num
    patch_zip="$(find_apex_patch_zip "$APEX_RELEASE")" \
        || { warn "No APEX patch for release $APEX_RELEASE found in $DOWNLOAD_DIR."; exit 0; }
    patch_num="$(basename "$patch_zip" | sed -E 's/^p([0-9]+)_.*/\1/')"
    local bver bsrc
    IFS='|' read -r bver bsrc <<< "$(bundle_version "$patch_zip")"
    ok "APEX patch package: $patch_zip"
    hr
    log "Downloaded APEX patch : ${patch_num} for APEX ${APEX_RELEASE}"
    if [[ -n "$bver" ]]; then
        ok  "Patch version        : ${bver}   (from ${bsrc})"
    else
        warn "Patch version        : unknown (not found in images/apex_version.js or README)"
    fi

    # ---- 2. show status, then prompt: install? -------------------------------
    local status_tbl
    status_tbl="$(show_apex_status "$bver")"
    echo "$status_tbl"
    if [[ -n "$bver" ]] && ! grep -q 'PATCH AVAILABLE' <<< "$status_tbl"; then
        ok "All PDBs with APEX ${APEX_RELEASE} are already on ${bver} or newer."
    fi
    if ! confirm "Can I install the latest Oracle APEX patch ${patch_num} (${bver:-APEX ${APEX_RELEASE}})?"; then
        log "Patch NOT installed (answer: no). The file stays in $DOWNLOAD_DIR."
        exit 0
    fi
    warn "Recommended: stop ORDS / the web listener (or block APEX access) while the patch runs."

    # ---- 3. prompt: PDB ------------------------------------------------------
    local first_loop=1
    while true; do
        [[ $first_loop -eq 1 ]] || show_apex_status "$bver"
        first_loop=0
        local pdb line mode ver
        read -r -p "${c_cyn}Enter the PDB to patch (or 'q' to quit): ${c_off}" pdb || break
        pdb="${pdb^^}"
        [[ "$pdb" == "Q" ]] && break
        [[ "$pdb" =~ ^[A-Z0-9_\$#]+$ ]] || { warn "Invalid name."; continue; }

        line="$(awk -F'|' -v p="$pdb" '$1==p' <<< "$CONTAINERS")"
        [[ -n "$line" ]] || { warn "Container $pdb not found."; continue; }
        IFS='|' read -r _ mode ver _ <<< "$line"
        [[ "$mode" == "READ WRITE" ]] || { warn "$pdb is $mode - it must be open READ WRITE."; continue; }
        [[ "$ver" == "${APEX_RELEASE}."* ]] \
            || { warn "$pdb has APEX $ver - patch $patch_num is for APEX ${APEX_RELEASE} only."; continue; }

        # Same patch number is reused for every newer bundle of a release,
        # so show WHAT is installed (patch_version / installed_on).
        local applied rc_q
        applied="$(run_sql "alter session set container = \"${pdb}\";
alter session set nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
select patch_number||' | patch_version '||to_char(patch_version)||' | installed '||to_char(installed_on)
  from apex_patches where patch_number = ${patch_num} order by installed_on;" 2>&1)"
        rc_q=$?
        if [[ $rc_q -ne 0 ]]; then
            warn "Could not read APEX_PATCHES in $pdb - skipping the 'already applied' check:"
            grep -E 'ORA-|SP2-' <<< "$applied" | head -3
        elif [[ -n "$(tr -d '[:space:]' <<< "$applied")" ]]; then
            warn "Patch $patch_num is already registered in $pdb (APEX ${ver}):"
            sed '/^[[:space:]]*$/d; s/^/           /' <<< "$applied"
            warn "APEX reuses this patch number for newer bundles of ${APEX_RELEASE}."
            warn "Re-apply only if the downloaded bundle is newer (see README in the zip)."
            confirm "Re-apply anyway?" || continue
        fi

        if confirm "Install APEX patch ${patch_num} into ${pdb} (APEX ${ver}) now?"; then
            install_patch_into "$pdb" "$patch_zip" "$patch_num"
            CONTAINERS="$(list_containers)"
            show_apex_status "$bver"
        fi
        confirm "Install the patch into another PDB?" || break
    done
    ok "Done. Run log: $RUN_LOG"
}

# ----------------------------- main ------------------------------------------
case "${1:-}" in
    setup)   do_setup ;;
    run)     do_db ;;
    version) pick_java; "$JAVA" -jar "$AU_JAR" -version ;;
    *) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
