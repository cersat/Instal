#!/bin/bash
# instal — поиск, установка и обновление пакетов across apt/python3(apt)/snap/flatpak/brew/npm/cargo
set -uo pipefail

PROG="instal"

usage() {
    cat <<'EOF'
Использование:
  instal                     — эта справка
  instal list                — список всех установленных пакетов (apt, python3, snap, flatpak, brew, npm, cargo)
  instal list <менеджер>     — список пакетов только одного менеджера (apt/python/snap/flatpak/brew/npm/cargo)
  instal list <кейворд>      — список пакетов (по всем менеджерам), имя которых содержит кейворд
  instal find <пакет>        — найти пакет во всех менеджерах, показать пронумерованные варианты
  instal get  <пакет> [N]    — установить пакет (без N — первый найденный вариант, с N — вариант №N из "instal find")
  instal upgrade             — обновить все пакеты во всех менеджерах
  instal upgrade <пакет> [N] — обновить один установленный пакет (если стоит в нескольких менеджерах — номер как у "instal get")
  instal remove <пакет>      — удалить установленный пакет
EOF
}

# ---------- resolve brew ----------
BREW_BIN=""
resolve_brew() {
    if command -v brew >/dev/null 2>&1; then BREW_BIN="brew"; return 0; fi
    for p in /home/linuxbrew/.linuxbrew/bin/brew "$HOME/.linuxbrew/bin/brew"; do
        if [ -x "$p" ]; then BREW_BIN="$p"; return 0; fi
    done
    return 1
}

# ================= installed lists: "name\tversion" per line =================

installed_list_apt() {
    dpkg-query -W -f='${Package}\t${Version}\n' 2>/dev/null | grep -v '^python3-'
}

installed_list_python() {
    dpkg-query -W -f='${Package}\t${Version}\n' 2>/dev/null | grep '^python3-'
}

installed_list_snap() {
    command -v snap >/dev/null 2>&1 || return 0
    snap list 2>/dev/null | tail -n +2 | awk '{print $1"\t"$2}'
}

installed_list_flatpak() {
    command -v flatpak >/dev/null 2>&1 || return 0
    flatpak list --app --columns=application,version 2>/dev/null
}

installed_list_brew() {
    resolve_brew || return 0
    "$BREW_BIN" list --versions 2>/dev/null | awk '{print $1"\t"$2}'
}

installed_list_npm() {
    command -v npm >/dev/null 2>&1 || return 0
    npm ls -g --depth=0 2>/dev/null | grep -E '^[├└]── ' | sed -E 's/^[├└]── //' | \
        awk '{n=$0; sub(/@[^@]*$/,"",n); v=$0; sub(/^.*@/,"",v); print n"\t"v}'
}

installed_list_cargo() {
    command -v cargo >/dev/null 2>&1 || return 0
    cargo install --list 2>/dev/null | awk '
        /^[^ ].*:$/ {
            n=$1; v=$2
            gsub(/^v/,"",v); gsub(/:$/,"",v)
            print n"\t"v
        }
    '
}

# ================= search candidates: "manager\tid\tdisplay" per line =================

search_apt() {
    local pkg="$1" policy similar ver line name desc
    policy="$(LC_ALL=C apt-cache policy "$pkg" 2>/dev/null)"
    if echo "$policy" | grep -q "Candidate:" && ! echo "$policy" | grep -q "Candidate: (none)"; then
        ver=$(echo "$policy" | awk '/Candidate:/{print $2}')
        printf "apt\t%s\t%s (версия %s)\n" "$pkg" "$pkg" "$ver"
    fi
    similar=$(LC_ALL=C apt-cache search "^${pkg}" 2>/dev/null | awk -v p="$pkg" '$1!=p' | head -5)
    if [ -n "$similar" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            name="${line%% *}"
            desc="${line#*- }"
            printf "apt\t%s\t%s — %s\n" "$name" "$name" "$desc"
        done <<< "$similar"
    fi
}

search_python() {
    local pkg="$1" py_pkg policy ver
    py_pkg="python3-$pkg"
    policy="$(LC_ALL=C apt-cache policy "$py_pkg" 2>/dev/null)"
    if echo "$policy" | grep -q "Candidate:" && ! echo "$policy" | grep -q "Candidate: (none)"; then
        ver=$(echo "$policy" | awk '/Candidate:/{print $2}')
        printf "python\t%s\t%s (версия %s)\n" "$py_pkg" "$py_pkg" "$ver"
    fi
}

search_snap() {
    command -v snap >/dev/null 2>&1 || return 0
    local pkg="$1" out line name ver
    out="$(snap find "$pkg" 2>/dev/null | tail -n +2 | grep -i -- "$pkg" | head -5)"
    [ -z "$out" ] && return 0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        name=$(awk '{print $1}' <<< "$line")
        ver=$(awk '{print $2}' <<< "$line")
        printf "snap\t%s\t%s (версия %s)\n" "$name" "$name" "$ver"
    done <<< "$out"
}

search_flatpak() {
    command -v flatpak >/dev/null 2>&1 || return 0
    local pkg="$1" out
    out=$(flatpak search "$pkg" 2>/dev/null | awk -F'\t' -v p="$pkg" '
        NF>=6 { name=tolower($1); id=tolower($3); q=tolower(p); if (index(name,q) || index(id,q)) print }
    ' | head -5)
    [ -z "$out" ] && return 0
    local name desc appid ver branch remote
    while IFS=$'\t' read -r name desc appid ver branch remote; do
        [ -z "$appid" ] && continue
        printf "flatpak\t%s@%s\t%s — %s (%s)\n" "$appid" "$remote" "$name" "$desc" "$ver"
    done <<< "$out"
}

search_brew() {
    resolve_brew || return 0
    local pkg="$1" out name
    out=$("$BREW_BIN" search "/^${pkg}\$/" 2>/dev/null | grep -v '^==>')
    if [ -n "$out" ]; then
        while IFS= read -r name; do
            [ -z "$name" ] && continue
            printf "brew\t%s\t%s (точное совпадение)\n" "$name" "$name"
        done <<< "$out"
    fi
    "$BREW_BIN" search "$pkg" 2>/dev/null | grep -v '^==>' | grep -vFx "$pkg" | head -5 | while IFS= read -r name; do
        [ -z "$name" ] && continue
        printf "brew\t%s\t%s\n" "$name" "$name"
    done
}

search_npm() {
    command -v npm >/dev/null 2>&1 || return 0
    local pkg="$1" ver json
    ver=$(npm view "$pkg" version --silent 2>/dev/null | tail -1)
    if [ -n "$ver" ]; then
        printf "npm\t%s\t%s (версия %s)\n" "$pkg" "$pkg" "$ver"
    fi
    command -v jq >/dev/null 2>&1 || return 0
    json=$(timeout 15 npm search "$pkg" --json --searchlimit=10 --no-color 2>/dev/null)
    [ -z "$json" ] && return 0
    echo "$json" | jq -r --arg exact "$pkg" '
        .[]? | select(.name != $exact) | [.name, .version, (.description // "")] | @tsv
    ' 2>/dev/null | head -5 | while IFS=$'\t' read -r name nver desc; do
        [ -z "$name" ] && continue
        printf "npm\t%s\t%s (версия %s) — %s\n" "$name" "$name" "$nver" "$desc"
    done
}

search_cargo() {
    command -v cargo >/dev/null 2>&1 || return 0
    local pkg="$1" out line name ver
    out=$(cargo search "$pkg" --limit 5 2>/dev/null | grep -E '^[^ .]+ = ')
    [ -z "$out" ] && return 0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        name=$(awk -F' = ' '{print $1}' <<< "$line")
        ver=$(awk -F'"' '{print $2}' <<< "$line")
        [ -z "$name" ] && continue
        printf "cargo\t%s\t%s (версия %s)\n" "$name" "$name" "$ver"
    done <<< "$out"
}

find_candidates() {
    local pkg="$1"
    search_apt "$pkg"
    search_python "$pkg"
    search_snap "$pkg"
    search_flatpak "$pkg"
    search_brew "$pkg"
    search_npm "$pkg"
    search_cargo "$pkg"
}

declare -A CAND_MGR CAND_ID CAND_DISP
CAND_COUNT=0

enumerate_candidates() {
    local pkg="$1" mgr id disp i=0
    CAND_MGR=(); CAND_ID=(); CAND_DISP=()
    while IFS=$'\t' read -r mgr id disp; do
        [ -z "$mgr" ] && continue
        i=$((i+1))
        CAND_MGR[$i]="$mgr"; CAND_ID[$i]="$id"; CAND_DISP[$i]="$disp"
    done < <(find_candidates "$pkg")
    CAND_COUNT=$i
}

# ================= install / upgrade commands per manager =================

install_cmd_apt()     { sudo apt-get install -y "$1"; }
install_cmd_python()  { sudo apt-get install -y "$1"; }
install_cmd_snap()    { sudo snap install "$1"; }
install_cmd_flatpak() {
    local id="$1" appid="${id%@*}" remote="${id##*@}"
    [ "$remote" = "$id" ] && remote="flathub"
    flatpak install -y "$remote" "$appid"
}
install_cmd_brew()    { resolve_brew && "$BREW_BIN" install "$1"; }
install_cmd_npm()     { npm install -g "$1"; }
install_cmd_cargo()   { cargo install "$1"; }

upgrade_one_apt()     { sudo apt-get install -y --only-upgrade "$1"; }
upgrade_one_python()  { sudo apt-get install -y --only-upgrade "$1"; }
upgrade_one_snap()    { sudo snap refresh "$1"; }
upgrade_one_flatpak() { flatpak update -y "${1%@*}"; }
upgrade_one_brew()    { resolve_brew && "$BREW_BIN" upgrade "$1"; }
upgrade_one_npm()     { npm install -g "$1@latest"; }
upgrade_one_cargo()   { cargo install "$1" --force; }

remove_cmd_apt()     { sudo apt-get purge -y "$1"; }
remove_cmd_python()  { sudo apt-get purge -y "$1"; }
remove_cmd_snap()    { sudo snap remove "$1"; }
remove_cmd_flatpak() { flatpak uninstall -y "${1%@*}"; }
remove_cmd_brew()    { resolve_brew && "$BREW_BIN" uninstall "$1"; }
remove_cmd_npm()     { npm uninstall -g "$1"; }
remove_cmd_cargo()   { cargo uninstall "$1"; }

upgrade_all_cargo() {
    command -v cargo >/dev/null 2>&1 || return 0
    local name ver
    while IFS=$'\t' read -r name ver; do
        [ -z "$name" ] && continue
        cargo install "$name" --force
    done < <(installed_list_cargo)
}

# ================= generic diff-based reporting =================

print_status() {
    printf "[%-7s] %-26s %-12s %s\n" "$1" "$2" "$3" "$4"
}

# diff_and_report tag before after [filter_name] [show_unchanged]
# returns: 0 = printed something; 1 = nothing to print; 2 = filter given and not found at all
diff_and_report() {
    local tag="$1" before="$2" after="$3" filter="${4:-}" show_unchanged="${5:-0}"
    local -A bver aver
    local name ver any=0 filter_found=0

    while IFS=$'\t' read -r name ver; do
        [ -z "$name" ] && continue
        bver["$name"]="$ver"
    done <<< "$before"
    while IFS=$'\t' read -r name ver; do
        [ -z "$name" ] && continue
        aver["$name"]="$ver"
    done <<< "$after"

    local all_names
    all_names=$(printf '%s\n' "${!bver[@]}" "${!aver[@]}" | sort -u)

    while IFS= read -r name; do
        [ -z "$name" ] && continue
        if [ -n "$filter" ] && [ "$name" != "$filter" ]; then continue; fi
        [ -n "$filter" ] && filter_found=1
        local bv="${bver[$name]:-}" av="${aver[$name]:-}"
        if [ -n "$bv" ] && [ -n "$av" ]; then
            if [ "$bv" != "$av" ]; then
                print_status "$tag" "$name" "обновлён" "$bv -> $av"
                any=1
            elif [ "$show_unchanged" = "1" ]; then
                print_status "$tag" "$name" "не обновлён" "уже последняя версия ($av)"
                any=1
            fi
        elif [ -z "$bv" ] && [ -n "$av" ]; then
            print_status "$tag" "$name" "установлен" "$av"
            any=1
        elif [ -n "$bv" ] && [ -z "$av" ]; then
            print_status "$tag" "$name" "удалён" "была $bv"
            any=1
        fi
    done <<< "$all_names"

    if [ -n "$filter" ] && [ "$filter_found" -eq 0 ]; then
        return 2
    fi
    [ "$any" -eq 1 ] && return 0 || return 1
}

candidate_name() {
    local mgr="$1" id="$2"
    case "$mgr" in
        flatpak) echo "${id%@*}" ;;
        *) echo "$id" ;;
    esac
}

is_installed_in() {
    awk -F'\t' -v p="$2" '$1==p{f=1} END{exit !f}' <<< "$1"
}

# ================= commands =================

cmd_list() {
    local arg="${1:-}" mgr lines count total=0
    local all_mgrs="apt python snap flatpak brew npm cargo"
    local mgrs="$all_mgrs" keyword=""

    if [ -n "$arg" ]; then
        if printf '%s\n' $all_mgrs | grep -qx -- "$arg"; then
            mgrs="$arg"
        else
            keyword="$arg"
        fi
    fi

    for mgr in $mgrs; do
        lines="$(installed_list_"$mgr" 2>/dev/null)"
        if [ -n "$keyword" ]; then
            lines="$(printf '%s\n' "$lines" | awk -F'\t' -v k="$keyword" '
                BEGIN { k = tolower(k) }
                $1 != "" && index(tolower($1), k) { print }
            ')"
        fi
        [ -z "$lines" ] && continue
        count=$(printf '%s\n' "$lines" | grep -c .)
        echo "== [$mgr] ($count) =="
        printf '%s\n' "$lines" | sort | while IFS=$'\t' read -r name ver; do
            [ -z "$name" ] && continue
            printf "  %-28s %s\n" "$name" "$ver"
        done
        echo
        total=$((total + count))
    done
    echo "Всего пакетов: $total"
}

cmd_find() {
    local pkg="${1:-}" n
    if [ -z "$pkg" ]; then echo "Использование: instal find <пакет>"; exit 1; fi
    echo "Поиск \"$pkg\"..."
    echo
    enumerate_candidates "$pkg"
    if [ "$CAND_COUNT" -eq 0 ]; then
        echo "Ничего не найдено ни в одном источнике."
        exit 1
    fi
    for ((n = 1; n <= CAND_COUNT; n++)); do
        printf "%2d) [%-7s] %s\n" "$n" "${CAND_MGR[$n]}" "${CAND_DISP[$n]}"
    done
}

cmd_get() {
    local pkg="${1:-}" idx="${2:-1}"
    if [ -z "$pkg" ]; then echo "Использование: instal get <пакет> [номер]"; exit 1; fi
    enumerate_candidates "$pkg"
    if [ "$CAND_COUNT" -eq 0 ]; then
        echo "Пакет \"$pkg\" не найден ни в одном источнике."
        exit 1
    fi
    if ! [[ "$idx" =~ ^[0-9]+$ ]] || [ "$idx" -lt 1 ] || [ "$idx" -gt "$CAND_COUNT" ]; then
        echo "Нет варианта №$idx (всего найдено: $CAND_COUNT). Запустите 'instal find $pkg', чтобы увидеть номера."
        exit 1
    fi

    local mgr="${CAND_MGR[$idx]}" id="${CAND_ID[$idx]}" name
    name="$(candidate_name "$mgr" "$id")"
    local before after logf rc
    before="$(installed_list_"$mgr" 2>/dev/null)"
    logf=$(mktemp)
    "install_cmd_${mgr}" "$id" >"$logf" 2>&1
    rc=$?
    after="$(installed_list_"$mgr" 2>/dev/null)"

    if ! diff_and_report "$mgr" "$before" "$after" "$name" 1; then
        if [ "$rc" -ne 0 ]; then
            echo "[$mgr] $name — ошибка установки:"
            tail -20 "$logf" | sed 's/^/    /'
        else
            print_status "$mgr" "$name" "не обновлён" "статус не определён"
        fi
    fi
    rm -f "$logf"
}

cmd_upgrade_one() {
    local pkg="$1" idx="${2:-}" mgr name before after logf rc

    if [ -n "$idx" ]; then
        # N — это номер из "instal find <пакет>" (та же нумерация, что у "instal get")
        if ! [[ "$idx" =~ ^[0-9]+$ ]]; then
            echo "Номер должен быть числом: instal upgrade <пакет> <номер>"
            exit 1
        fi
        enumerate_candidates "$pkg"
        if [ "$idx" -lt 1 ] || [ "$idx" -gt "$CAND_COUNT" ]; then
            echo "Нет варианта №$idx (всего найдено: $CAND_COUNT). Запустите 'instal find $pkg', чтобы увидеть номера."
            exit 1
        fi
        mgr="${CAND_MGR[$idx]}"
        name="$(candidate_name "$mgr" "${CAND_ID[$idx]}")"
        if ! is_installed_in "$(installed_list_"$mgr" 2>/dev/null)" "$name"; then
            echo "Вариант №$idx ([$mgr] $name) не установлен. Чтобы установить: instal get $pkg $idx"
            exit 1
        fi
    else
        local -a inst_mgrs=()
        for mgr in apt python snap flatpak brew npm cargo; do
            is_installed_in "$(installed_list_"$mgr" 2>/dev/null)" "$pkg" && inst_mgrs+=("$mgr")
        done
        if [ "${#inst_mgrs[@]}" -eq 0 ]; then
            echo "Пакет \"$pkg\" не установлен ни в одном поддерживаемом менеджере."
            exit 1
        fi
        if [ "${#inst_mgrs[@]}" -gt 1 ]; then
            echo "Пакет \"$pkg\" установлен сразу в нескольких менеджерах: ${inst_mgrs[*]}"
            echo "Обновляю в [${inst_mgrs[0]}]. Чтобы выбрать другой вариант — посмотрите номера в 'instal find $pkg' и укажите: instal upgrade $pkg <номер>."
            echo
        fi
        mgr="${inst_mgrs[0]}"
        name="$pkg"
    fi

    before="$(installed_list_"$mgr" 2>/dev/null)"
    logf=$(mktemp)
    "upgrade_one_${mgr}" "$name" >"$logf" 2>&1
    rc=$?
    after="$(installed_list_"$mgr" 2>/dev/null)"
    if ! diff_and_report "$mgr" "$before" "$after" "$name" 1; then
        if [ "$rc" -ne 0 ]; then
            echo "[$mgr] $name — ошибка обновления:"
            tail -20 "$logf" | sed 's/^/    /'
        fi
    fi
    rm -f "$logf"
}

cmd_remove() {
    local pkg="$1" mgr before after logf rc found=0
    for mgr in apt python snap flatpak brew npm cargo; do
        before="$(installed_list_"$mgr" 2>/dev/null)"
        is_installed_in "$before" "$pkg" || continue
        found=1
        logf=$(mktemp)
        "remove_cmd_${mgr}" "$pkg" >"$logf" 2>&1
        rc=$?
        after="$(installed_list_"$mgr" 2>/dev/null)"
        if is_installed_in "$after" "$pkg"; then
            echo "[$mgr] $pkg — не удалён (код $rc):"
            tail -20 "$logf" | sed 's/^/    /'
        else
            print_status "$mgr" "$pkg" "удалён" ""
        fi
        rm -f "$logf"
    done
    if [ "$found" -eq 0 ]; then
        echo "Пакет \"$pkg\" не установлен ни в одном поддерживаемом менеджере."
        exit 1
    fi
}

cmd_upgrade_all() {
    echo "Обновление всех пакетных менеджеров..."
    echo
    local any=0 b a logf rc

    b="$(installed_list_apt)"
    local b_py; b_py="$(installed_list_python)"
    logf=$(mktemp)
    { sudo apt-get update -y; sudo apt-get upgrade -y; } >"$logf" 2>&1
    rc=$?
    a="$(installed_list_apt)"
    local a_py; a_py="$(installed_list_python)"
    diff_and_report apt "$b" "$a" "" 0 && any=1
    diff_and_report python "$b_py" "$a_py" "" 0 && any=1
    if [ "$rc" -ne 0 ]; then
        echo "[apt] предупреждение: код завершения $rc, подробности: $logf"
    else
        rm -f "$logf"
    fi

    if command -v snap >/dev/null 2>&1; then
        b="$(installed_list_snap)"
        sudo snap refresh >/dev/null 2>&1
        a="$(installed_list_snap)"
        diff_and_report snap "$b" "$a" "" 0 && any=1
    fi

    if command -v flatpak >/dev/null 2>&1; then
        b="$(installed_list_flatpak)"
        flatpak update -y >/dev/null 2>&1
        a="$(installed_list_flatpak)"
        diff_and_report flatpak "$b" "$a" "" 0 && any=1
    fi

    if resolve_brew; then
        b="$(installed_list_brew)"
        if [ -n "$b" ]; then
            "$BREW_BIN" update >/dev/null 2>&1
            "$BREW_BIN" upgrade >/dev/null 2>&1
            a="$(installed_list_brew)"
            diff_and_report brew "$b" "$a" "" 0 && any=1
        fi
    fi

    if command -v npm >/dev/null 2>&1; then
        b="$(installed_list_npm)"
        npm update -g >/dev/null 2>&1
        a="$(installed_list_npm)"
        diff_and_report npm "$b" "$a" "" 0 && any=1
    fi

    if command -v cargo >/dev/null 2>&1; then
        b="$(installed_list_cargo)"
        upgrade_all_cargo >/dev/null 2>&1
        a="$(installed_list_cargo)"
        diff_and_report cargo "$b" "$a" "" 0 && any=1
    fi

    echo
    [ "$any" -eq 0 ] && echo "Все пакеты уже обновлены."
}

# ================= dispatch =================

sub="${1:-}"
case "$sub" in
    "")
        usage
        ;;
    list)
        shift
        cmd_list "$@"
        ;;
    find)
        shift
        cmd_find "$@"
        ;;
    get)
        shift
        cmd_get "$@"
        ;;
    upgrade)
        shift
        if [ -z "${1:-}" ]; then
            cmd_upgrade_all
        else
            cmd_upgrade_one "$1" "${2:-}"
        fi
        ;;
    remove)
        shift
        if [ -z "${1:-}" ]; then
            echo "Использование: instal remove <пакет>"
            exit 1
        fi
        cmd_remove "$1"
        ;;
    -h|--help|help)
        usage
        ;;
    *)
        echo "Неизвестная команда: $sub"
        echo
        usage
        exit 1
        ;;
esac
