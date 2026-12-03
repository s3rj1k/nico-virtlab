#!/usr/bin/env bash
# Registers DPU hosts as DPF-managed ExpectedMachines, wiping nothing.
# One host from env, or every entry of an expected_machines JSON file (NICo format).
# Seeds the site-wide BMC and UEFI credentials too, SITE_BMC_PASSWORD or random.
# SITE_BMC_PASSWORD=factory reuses the host password.
#   DPU_HOST_BMC_MAC=aa:bb:.. DPU_HOST_SERIAL=XYZ DPU_HOST_BMC_PASSWORD=.. lab/scripts/register-dpu.sh
#   DPU_HOSTS_FILE=expected-machines.json lab/scripts/register-dpu.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ADMIN="${HERE}/admin-cli.sh"

# Args: name bmc_mac serial user password bmc_ip dpu_serials_csv interfaces_json
register_one() {
  local name="${1:-dpuhost-$3}" mac="$2" serial="$3" user="$4" pass="$5" ip="$6" serials="$7" ifaces="$8"
  # No upsert, so drop this host's own row first. A miss on the first run is fine.
  "$ADMIN" expected-machine delete "$mac" >/dev/null 2>&1 &&
    echo "removed existing ExpectedMachine for $mac"
  local args=(
    --bmc-mac-address "$mac"
    --bmc-username "$user"
    --bmc-password "$pass"
    --chassis-serial-number "$serial"
    --dpf-enabled true
    --dpu-policy manage
    --disable-lockdown "${DPU_HOST_DISABLE_LOCKDOWN:-false}"
    --meta-name "$name"
    --meta-description "registered by register-dpu.sh"
  )
  [[ -n "$ip" ]] && args+=(--bmc-ip-address "$ip")
  [[ -n "$ifaces" && "$ifaces" != "null" ]] && args+=(--interfaces "$ifaces")
  local s _serials
  IFS=',' read -r -a _serials <<< "$serials"
  for s in "${_serials[@]}"; do [[ -n "$s" ]] && args+=(--fallback-dpu-serial-number "$s"); done
  echo "registering ExpectedMachine $name (bmc=$mac${ip:+ @ $ip} serial=$serial dpf=true)..."
  "$ADMIN" expected-machine add "${args[@]}"
}

# One shot credentials, a rerun keeps the first seed. Output may carry the password.
seed() {
  local out
  out=$("$ADMIN" "$@" 2>&1) && return 0
  grep -qE 'already exists|Not support to reset' <<<"$out" && return 0
  echo "ERROR: seeding $1 $2 failed" >&2
  return 1
}

# Site exploration needs these before any host. NICo sets the root one on every BMC,
# some refuse access while it is still the factory password.
seed_site() { # seed_site FACTORY_PASSWORD
  local pw="${SITE_BMC_PASSWORD:-$(openssl rand -base64 18 | tr '+/' 'xy')}"
  [[ "$pw" == factory ]] && pw="$1"
  [[ -n "$pw" ]] || {
    echo "ERROR: no factory password to reuse for the site-wide credentials" >&2
    exit 1
  }
  seed credential add-bmc --kind=site-wide-root --username root --password "$pw"
  seed credential add-uefi --kind=dpu --password="$pw"
  seed credential add-uefi --kind=host --password="$pw"
}

"$ADMIN" set create-machines --enable >/dev/null

if [[ -n "${DPU_HOSTS_FILE:-}" ]]; then
  n="$(jq '.expected_machines | length' "$DPU_HOSTS_FILE")"
  [[ "$n" =~ ^[1-9][0-9]*$ ]] || {
    echo "ERROR: no expected_machines in $DPU_HOSTS_FILE" >&2
    exit 1
  }
  seed_site "$(jq -r '.expected_machines[0].bmc_password // empty' "$DPU_HOSTS_FILE")"
  for ((i = 0; i < n; i++)); do
    e="$(jq -c ".expected_machines[$i]" "$DPU_HOSTS_FILE")"
    f() { jq -r "$1 // empty" <<< "$e"; }
    register_one \
      "$(f '.metadata.name')" "$(f '.bmc_mac_address')" "$(f '.chassis_serial_number')" \
      "$(f '.bmc_username')" "$(f '.bmc_password')" "$(f '.bmc_ip_address')" \
      "$(jq -r '(.fallback_dpu_serial_numbers // []) | join(",")' <<< "$e")" \
      "$(jq -c '.interfaces // empty' <<< "$e")"
  done
else
  seed_site "${DPU_HOST_BMC_PASSWORD:-}"
  register_one \
    "${DPU_HOST_NAME:-dpuhost1}" \
    "${DPU_HOST_BMC_MAC:?set DPU_HOST_BMC_MAC, the host BMC MAC}" \
    "${DPU_HOST_SERIAL:?set DPU_HOST_SERIAL, the chassis serial}" \
    "${DPU_HOST_BMC_USERNAME:-root}" \
    "${DPU_HOST_BMC_PASSWORD:?set DPU_HOST_BMC_PASSWORD}" \
    "${DPU_HOST_BMC_IP:-}" "${DPU_HOST_DPU_SERIALS:-}" "${DPU_HOST_INTERFACES:-}"
fi
echo "watch it with: lab/scripts/admin-cli.sh machine show"
