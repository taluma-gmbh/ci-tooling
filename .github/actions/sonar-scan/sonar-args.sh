#!/usr/bin/env bash
# Wird von .github/actions/sonar-scan/action.yml und von test/sonar-args.test.sh genutzt.

# skip=true und Absender aus skip_actors scannen nicht: deren Läufe bringen keine neuen Codezeilen.
should_scan() {
  local actor="$1" skip="$2" skip_actors="$3" entry
  if [ "$skip" = "true" ]; then
    return 1
  fi
  local IFS=','
  for entry in $skip_actors; do
    entry="${entry//[[:space:]]/}"
    if [ -n "$entry" ] && [ "$entry" = "$actor" ]; then
      return 1
    fi
  done
  return 0
}

# quality_gate_blocks <event_name> <ref_name> <policy> <blocking_refs>
# Vorschau-Branches analysieren ohne Gate-Wait, ihre New-Code-Baseline ist nach Merges
# aus main nicht belastbar; main und PR-Analyse haben sie.
quality_gate_blocks() {
  local entry
  case "$3" in
    block) return 0 ;;
    off) return 1 ;;
  esac
  if [ "$1" = "pull_request" ]; then
    return 0
  fi
  local IFS=','
  for entry in $4; do
    entry="${entry//[[:space:]]/}"
    if [ -n "$entry" ] && [ "$entry" = "$2" ]; then
      return 0
    fi
  done
  return 1
}

# scope_args <event_name> <branch_name> <pr_number> <pr_head> <pr_base>
scope_args() {
  if [ "$1" = "pull_request" ]; then
    printf -- '-Dsonar.pullrequest.key=%s -Dsonar.pullrequest.branch=%s -Dsonar.pullrequest.base=%s' "$3" "$4" "$5"
  else
    printf -- '-Dsonar.branch.name=%s' "$2"
  fi
}

# Branch-Analysen brauchen sonar.newCode.referenceBranch: ohne Referenz fällt SonarQube auf
# PREVIOUS_VERSION zurück, und alter Code aus main gilt als neuer Code des Vorschau-Branches.
# Pull Requests bringen die Referenz über sonar.pullrequest.base. sonar.referenceBranch ignoriert
# SonarQube (verifiziert an 26.10: New-Code-Definition bleibt PREVIOUS_VERSION).
# Liest SONAR_EVENT, SONAR_BRANCH, SONAR_PR_NUMBER, SONAR_PR_HEAD, SONAR_PR_BASE, SONAR_VERSION,
# SONAR_TIMEOUT, SONAR_GATE_WAIT, SONAR_REFERENCE_BRANCH und SONAR_EXTRA_ARGS aus der Umgebung.
scanner_args() {
  local event="${SONAR_EVENT:-}" branch="${SONAR_BRANCH:-}" out
  out="$(scope_args "$event" "$branch" "${SONAR_PR_NUMBER:-}" "${SONAR_PR_HEAD:-}" "${SONAR_PR_BASE:-}")"
  # Nicht sonar.ws.timeout: nur Fallback dieses Werts, meldet eine Deprecation-Warnung.
  out="$out -Dsonar.scanner.socketTimeout=${SONAR_TIMEOUT:-180}"
  if [ "${SONAR_GATE_WAIT:-}" = "true" ]; then
    out="$out -Dsonar.qualitygate.wait=true"
  fi
  if [ "$event" != "pull_request" ] && [ -n "${SONAR_REFERENCE_BRANCH:-}" ] \
    && [ "$SONAR_REFERENCE_BRANCH" != "$branch" ]; then
    out="$out -Dsonar.newCode.referenceBranch=$SONAR_REFERENCE_BRANCH"
  fi
  if [ -n "${SONAR_VERSION:-}" ]; then
    out="$out -Dsonar.projectVersion=$SONAR_VERSION"
  fi
  if [ -n "${SONAR_EXTRA_ARGS:-}" ]; then
    out="$out $SONAR_EXTRA_ARGS"
  fi
  printf '%s' "$out"
}

# Ein Argument pro Zeile; Anführungszeichen fassen Werte mit Leerzeichen zusammen. Reine
# Leerzeichen-Zerlegung würde «-Dsonar.projectName="E-Rechnung Service"» still abschneiden.
scanner_words() {
  [ -n "${1//[[:space:]]/}" ] || return 0
  printf '%s' "$1" | xargs -r -n1 printf '%s\n'
}

# Die Fehlermeldung geht nach stderr, damit sie ein Aufrufer mit $(scanner_mode ...) nicht einfängt.
scanner_mode() {
  case "$1" in
    ''|cli) printf 'cli' ;;
    maven) printf 'maven' ;;
    *)
      echo "::error::scanner muss cli oder maven sein, erhalten: $1" >&2
      return 1
      ;;
  esac
}

# Kein -Dsonar.token/-Dsonar.host.url: das Plugin liest SONAR_TOKEN und SONAR_HOST_URL aus der
# Umgebung, ein Argument wäre im Prozessverzeichnis des Runners lesbar.
maven_scan() {
  local -a args=()
  mapfile -t args < <(scanner_words "$1")
  mvn -B sonar:sonar "${args[@]}"
}

# Für den Cache-Schlüssel; ohne Antwort «unknown», ein nicht erreichbarer Server bricht nichts ab.
sonar_server_version() {
  local host="${1%/}" version=''
  if [ -n "$host" ]; then
    version=$(curl -fsS --max-time 20 "$host/api/server/version" 2>/dev/null) || version=''
  fi
  printf '%s' "${version:-unknown}"
}

require_token() {
  if [ -z "$1" ]; then
    echo "::error::sonar-token ist leer. SONAR_TOKEN im aufrufenden Repo (oder als Org-Secret) hinterlegen."
    return 1
  fi
}

