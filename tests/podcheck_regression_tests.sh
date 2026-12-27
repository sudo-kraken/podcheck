#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_dir="$(mktemp -d)"
fake_bin="${tmp_dir}/bin"
collector_dir="${tmp_dir}/collector"
log_file="${tmp_dir}/commands.log"
mkdir -p "$fake_bin" "$collector_dir"
trap 'rm -rf "$tmp_dir"' EXIT

cat > "${fake_bin}/curl" <<'CURL'
#!/usr/bin/env bash
range_end=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -r)
      range_end="${2##*-}"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done

printf '%s\n' 'VERSION="v1.3.4"'
if [[ "$range_end" -ge 200 ]]; then
  printf '%s\n' '# ChangeNotes: regression test fixture'
fi
CURL

cat > "${fake_bin}/regctl" <<'REGCTL'
#!/usr/bin/env bash
if [[ "${1:-}" == "version" ]]; then
  printf '%s\n' 'regctl fixture'
  exit 0
fi

if [[ -n "${REGCTL_ERROR:-}" ]]; then
  printf '%s\n' "$REGCTL_ERROR" >&2
  exit 1
fi

image="${@: -1}"
digest="${REGCTL_DIGEST:-sha256:abc}"
printf '%s\n' "${image%@*}@${digest}"
REGCTL

cat > "${fake_bin}/jq" <<'JQ'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  printf '%s\n' 'jq-1.6-fixture'
  exit 0
fi

if [[ "${1:-}" != "-r" ]]; then
  printf 'unsupported jq fixture call: %s\n' "$*" >&2
  exit 1
fi

query="$2"
input="$(cat)"
if [[ "$input" == "{}" ]]; then
  printf '%s\n' 'null'
  exit 0
fi

case "$query" in
  *'com.docker.compose.project.working_dir'*)
    sed -n 's/.*"working_dir":"\([^"]*\)".*/\1/p' <<< "$input"
    ;;
  *'com.docker.compose.project.config_files'*)
    sed -n 's/.*"config_files":"\([^"]*\)".*/\1/p' <<< "$input"
    ;;
  *'com.docker.compose.service'*)
    sed -n 's/.*"service":"\([^"]*\)".*/\1/p' <<< "$input"
    ;;
  *'com.docker.compose.project.environment_file'*)
    printf '%s\n' 'null'
    ;;
  *'sudo-kraken.podcheck.update'*)
    printf '%s\n' 'null'
    ;;
  *'sudo-kraken.podcheck.restart-stack'*)
    printf '%s\n' 'null'
    ;;
  *'sudo-kraken.podcheck.only-specific-container'*)
    sed -n 's/.*"only_specific":"\([^"]*\)".*/\1/p' <<< "$input"
    ;;
  *)
    printf '%s\n' 'null'
    ;;
esac
JQ

cat > "${fake_bin}/podman" <<'PODMAN'
#!/usr/bin/env bash
set -euo pipefail

log() {
  printf '%s\n' "$*" >> "${FAKE_PODMAN_LOG}"
}

extract_format() {
  local format=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --format|-f)
        format="$2"
        shift 2
        ;;
      *)
        shift
        ;;
    esac
  done
  printf '%s\n' "$format"
}

pod_for_container() {
  local container="$1"
  local pair
  for pair in ${FAKE_PODS:-}; do
    if [[ "${pair%%=*}" == "$container" ]]; then
      printf '%s' "${pair#*=}"
      return 0
    fi
  done
}

case "${1:-}" in
  info)
    exit 0
    ;;
  compose)
    shift
    if [[ "${1:-}" == "version" ]]; then
      exit 0
    fi
    printf 'compose' >> "${FAKE_PODMAN_LOG}"
    for arg in "$@"; do
      printf ' [%s]' "$arg" >> "${FAKE_PODMAN_LOG}"
    done
    printf '\n' >> "${FAKE_PODMAN_LOG}"
    exit 0
    ;;
  ps)
    log "ps $*"
    format="$(extract_format "${@:2}")"
    for container in ${FAKE_CONTAINERS}; do
      if [[ "$format" == *'.PodName'* ]]; then
        printf '%s|%s\n' "$container" "$(pod_for_container "$container")"
      else
        printf '%s\n' "$container"
      fi
    done
    exit 0
    ;;
  container)
    if [[ "${2:-}" != "inspect" ]]; then
      printf 'unexpected podman container call: %s\n' "$*" >&2
      exit 1
    fi
    container="${@: -1}"
    format="$(extract_format "${@:3}")"
    if [[ "$container" == "${FAKE_TRANSIENT_INSPECT_CONTAINER:-}" ]] &&
       [[ "$format" == *'.Config.Image'* ]]; then
      inspect_count=0
      if [[ -f "${FAKE_TRANSIENT_INSPECT_STATE:-}" ]]; then
        inspect_count="$(cat "$FAKE_TRANSIENT_INSPECT_STATE")"
      fi
      ((inspect_count+=1))
      printf '%s\n' "$inspect_count" > "$FAKE_TRANSIENT_INSPECT_STATE"
      if [[ "$inspect_count" -eq "${FAKE_TRANSIENT_INSPECT_AT:-0}" ]]; then
        log "container inspect transient failure $container"
        printf 'no such container: %s\n' "$container" >&2
        exit 1
      fi
    fi
    case "$format" in
      *'json .Config.Labels'*)
        if [[ "${FAKE_COMPOSE_LABELS:-false}" == true ]]; then
          only_specific="null"
          if [[ "$container" == "svc-a" ]]; then
            only_specific="true"
          fi
          printf '{"working_dir":"%s","config_files":"compose.yml","service":"%s","only_specific":"%s"}\n' \
            "$FAKE_PROJECT_DIR" "$container" "$only_specific"
        else
          printf '%s\n' '{}'
        fi
        ;;
      *'.Config.Image'*)
        printf 'registry.example/%s:latest\n' "$container"
        ;;
      *'.Image}}'*)
        printf 'sha256:%s\n' "$container"
        ;;
      *'.State.Status'*)
        printf '%s\n' 'running'
        ;;
      *'PODMAN_SYSTEMD_UNIT'*)
        printf '%s\n' '<no value>'
        ;;
      *)
        printf '\n'
        ;;
    esac
    exit 0
    ;;
  image)
    if [[ "${2:-}" == "inspect" ]]; then
      image_id="${3#sha256:}"
      printf '[registry.example/%s:latest@sha256:abc]\n' "$image_id"
      exit 0
    fi
    ;;
  pull)
    log "pull $2"
    exit 0
    ;;
esac

printf 'unexpected podman call: %s\n' "$*" >&2
exit 1
PODMAN

chmod +x "${fake_bin}/curl" "${fake_bin}/regctl" "${fake_bin}/jq" "${fake_bin}/podman"

export PATH="${fake_bin}:${PATH}"
export FAKE_PODMAN_LOG="$log_file"
export FAKE_CONTAINERS="web db"
export FAKE_PODS="web=matrix db=luanti"
export ContainerInspectRetryDelay=0

no_config_dir="${tmp_dir}/no-config"
mkdir -p "${no_config_dir}/home"
cp "${repo_root}/podcheck.sh" "${no_config_dir}/podcheck.sh"
HOME="${no_config_dir}/home" bash "${no_config_dir}/podcheck.sh" -n > "${tmp_dir}/no-config.log"
grep -Fq 'Starting container update check' "${tmp_dir}/no-config.log"

for count in 51 101; do
  FAKE_CONTAINERS="$(seq -f 'app%g' 1 "$count")" \
    bash "${repo_root}/podcheck.sh" -n > "${tmp_dir}/progress.log"
  grep -Fq "] $count/$count " "${tmp_dir}/progress.log"
done

header_changes="$(head -c 200 "${repo_root}/podcheck.sh" | sed -n "/ChangeNotes/s/# ChangeNotes: //p")"
[[ "$header_changes" == "v1.3.4 fixes update checks stopping with more than 50 containers" ]]

latest_snippet="$(curl --retry 3 --retry-delay 1 --connect-timeout 5 -sf -r 0-1024 "fixture")"
latest_changes="$(echo "${latest_snippet}" | sed -n "/ChangeNotes/s/# ChangeNotes: //p")"
[[ "$latest_changes" == "regression test fixture" ]]

: > "$log_file"
bash "${repo_root}/podcheck.sh" -n -c "$collector_dir" web,db > "${tmp_dir}/check.log"
grep -Fq 'name=^(web|db)$' "$log_file"
grep -Fq 'podcheck_total 2' "${collector_dir}/podcheck.prom"
grep -Fq 'podcheck_images_analyzed 2' "${collector_dir}/podcheck.prom"
pod_lines="$(grep ' » ' "${tmp_dir}/check.log")"
[[ "$pod_lines" == $'luanti » db\nmatrix » web' ]]

project_dir="${tmp_dir}/project with spaces"
mkdir -p "$project_dir"
export FAKE_PROJECT_DIR="$project_dir"
export FAKE_COMPOSE_LABELS=true
export FAKE_CONTAINERS="svc-a svc-b"
export FAKE_PODS="svc-a=matrix svc-b=luanti"
export REGCTL_DIGEST="sha256:def"
export FAKE_TRANSIENT_INSPECT_CONTAINER="svc-b"
export FAKE_TRANSIENT_INSPECT_AT=2
export FAKE_TRANSIENT_INSPECT_STATE="${tmp_dir}/inspect-count"

: > "$log_file"
bash "${repo_root}/podcheck.sh" -y svc-a,svc-b > "${tmp_dir}/update.log"
grep -Fq 'container inspect transient failure svc-b' "$log_file"
grep -Fq "[-f] [${project_dir}/compose.yml]" "$log_file"
grep -Fq 'up] [-d] [--force-recreate] [svc-a]' "$log_file"
grep -Fq 'luanti » svc-b' "${tmp_dir}/update.log"
grep -Fq 'matrix » svc-a' "${tmp_dir}/update.log"
up_count="$(grep -F ' [up] ' "$log_file" | wc -l)"
svc_target_count="$(grep -F 'up] [-d] [--force-recreate] [svc-a]' "$log_file" | wc -l)"
if [[ "$up_count" -ne 2 ]] || [[ "$svc_target_count" -ne 1 ]]; then
  printf '%s\n' 'Specific container selection leaked into the next compose update' >&2
  exit 1
fi

export FAKE_CONTAINERS="broken"
export FAKE_PODS="broken=matrix"
export REGCTL_ERROR="[MANIFEST_UNKNOWN] manifest unknown"
unset FAKE_TRANSIENT_INSPECT_CONTAINER FAKE_TRANSIENT_INSPECT_AT FAKE_TRANSIENT_INSPECT_STATE

bash "${repo_root}/podcheck.sh" -n > "${tmp_dir}/registry-error.log"
grep -Fq 'matrix » broken - [MANIFEST_UNKNOWN] manifest unknown' "${tmp_dir}/registry-error.log"

printf '%s\n' 'podcheck regression tests passed'
