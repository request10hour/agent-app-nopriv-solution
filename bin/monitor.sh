#!/usr/bin/env bash

agent_port="${AGENT_PORT:-15034}" # 앱 포트를 환경 변수로 받되 과제 기본값 15034 사용함
log_dir="${AGENT_LOG_DIR:-/var/log/agent-app}" # 로그 위치는 과제 기본 경로를 기준으로 함
log_file="$log_dir/monitor.log" # 누적 모니터링 로그 파일 경로 고정함
max_log_bytes=$((10 * 1024 * 1024)) # monitor.log 한 파일 최대 크기를 10MB로 제한함
max_backup_count=9 # 현재 monitor.log까지 합쳐 총 10개 파일을 유지하기 위한 백업 개수임
cpu_limit="20" # CPU 경고 기준은 과제 요구사항의 20% 사용함
mem_limit="10" # 메모리 경고 기준은 과제 요구사항의 10% 사용함
disk_limit="80" # 루트 파티션 디스크 경고 기준은 과제 요구사항의 80% 사용함
app_pattern='(^|[[:space:]/])([a]gent-app|[a]gent-app-linux-arm64)([[:space:]]|$)' # pgrep 자기 자신은 제외하고 제공 앱 실행 파일명만 인정함

find_agent_pid() {
    ps -eo pid=,stat=,args= | awk -v pattern="$app_pattern" '
        $2 !~ /^Z/ {
            command_line = $0
            sub(/^[[:space:]]*[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+/, "", command_line)
            if (command_line ~ pattern) {
                print $1
                exit
            }
        }
    ' # zombie 상태를 제외하고 실제 실행 중인 제공 앱 PID만 반환함
}

check_port_listen() {
    ss -H -ltn | awk -v port=":$agent_port" '$4 ~ port "$" { found = 1 } END { exit found ? 0 : 1 }' # LISTEN TCP 주소의 끝 포트가 15034인지 확인함
}

read_cpu_snapshot() {
    read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat # 커널 누적 CPU tick을 읽어 사용률 계산 기준으로 삼음
    idle_all=$((idle + iowait)) # idle 계열 tick을 합쳐 실제 미사용 시간으로 계산함
    non_idle=$((user + nice + system + irq + softirq + steal)) # 실행 계열 tick만 모아 CPU 사용 시간으로 계산함
    total=$((idle_all + non_idle)) # 두 값을 합쳐 전체 CPU tick 변화량의 분모로 사용함
    printf '%s %s\n' "$idle_all" "$total" # 호출부에서 이전/이후 snapshot 차이를 계산할 수 있게 반환함
}

collect_cpu_usage() {
    read -r idle_before total_before < <(read_cpu_snapshot) # 첫 번째 CPU snapshot 저장함
    sleep 1 # 짧은 간격을 두어 누적 tick 차이로 실제 사용률을 계산함
    read -r idle_after total_after < <(read_cpu_snapshot) # 두 번째 CPU snapshot 저장함
    idle_delta=$((idle_after - idle_before)) # 측정 구간 동안 증가한 idle tick 계산함
    total_delta=$((total_after - total_before)) # 측정 구간 동안 증가한 전체 tick 계산함
    awk -v idle_delta="$idle_delta" -v total_delta="$total_delta" 'BEGIN {
        if (total_delta <= 0) {
            printf "0.0"
        } else {
            printf "%.1f", (1 - idle_delta / total_delta) * 100
        }
    }' # 전체 tick 대비 non-idle 비율을 백분율로 출력함
}

collect_mem_usage() {
    awk '
        /^MemTotal:/ { total = $2 }
        /^MemAvailable:/ { available = $2 }
        END { printf "%.1f", (total - available) / total * 100 }
    ' /proc/meminfo # 사용 중인 메모리는 Total-Available 기준으로 계산함
}

collect_disk_usage() {
    df -P / | awk 'NR == 2 { gsub("%", "", $5); print $5 }' # 루트 파티션 사용률에서 % 기호를 제거해 숫자로 반환함
}

print_firewall_status() {
    ufw_checked="no" # UFW 설치 여부를 기억해 최종 경고 메시지를 구체화함
    ufw_status="" # UFW가 설치되지 않은 환경에서도 변수 참조가 단순하도록 기본값 둠

    if command -v ufw >/dev/null 2>&1; then # UFW가 설치된 환경이면 UFW 활성 상태를 우선 확인함
        ufw_checked="yes" # UFW가 있었지만 inactive일 수 있으므로 이후 firewalld도 확인함
        ufw_output="$(ufw status 2>/dev/null)" # 일반 계정에서 ufw status를 바로 읽을 수 있으면 그 결과를 사용함
        if [ -z "$ufw_output" ] && command -v sudo >/dev/null 2>&1; then # 권한 때문에 실패하면 비밀번호 없는 제한 sudo 확인을 시도함
            ufw_output="$(sudo -n "$(command -v ufw)" status 2>/dev/null)" # sudoers에 허용된 ufw status만 실행해 활성 상태를 확인함
        fi
        ufw_status="$(printf '%s\n' "$ufw_output" | awk -F': ' '/^Status:/ { print $2; exit }')" # ufw status 출력에서 active/inactive 값만 추출함
        if [ "$ufw_status" = "active" ]; then # active면 요구된 방화벽 활성 조건을 만족한 것으로 봄
            echo "Firewall status... [OK] UFW active"
            return
        fi
        if [ -r /etc/ufw/ufw.conf ] && grep -Eq '^ENABLED=yes' /etc/ufw/ufw.conf; then # status 명령이 막힌 환경에서는 설정 파일로 UFW enable 상태를 보조 확인함
            echo "Firewall status... [OK] UFW enabled"
            return
        fi
    fi

    if command -v firewall-cmd >/dev/null 2>&1; then # firewalld 기반 환경이면 daemon 실행 상태를 이어서 확인함
        if firewall-cmd --state 2>/dev/null | grep -qx "running"; then # running이면 활성 상태로 판단함
            echo "Firewall status... [OK] firewalld active"
        else
            echo "Firewall status... [WARNING] firewalld inactive"
        fi
        return
    fi

    if [ "$ufw_checked" = "yes" ]; then # UFW는 있었지만 active가 아니고 firewalld도 없으면 비활성으로 경고함
        echo "Firewall status... [WARNING] UFW inactive"
    else
        echo "Firewall status... [WARNING] UFW/firewalld not found" # 둘 다 없으면 경고만 남기고 스크립트는 계속 진행함
    fi
}

print_threshold_warning() {
    label="$1" # CPU/MEM/DISK 중 어떤 지표인지 출력용으로 받음
    value="$2" # 실제 측정값을 임계값과 비교함
    limit="$3" # 과제에서 지정한 임계값을 받음
    unit="$4" # 출력에 붙일 단위 문자열임

    if awk -v value="$value" -v limit="$limit" 'BEGIN { exit !(value > limit) }'; then # 소수 비교가 필요해 awk로 숫자 비교함
        echo "[WARNING] ${label} threshold exceeded (${value}${unit} > ${limit}${unit})"
    fi
}

rotate_logs_if_needed() {
    next_line_bytes="$1" # 이번에 추가할 로그 한 줄 길이를 받아 사전 회전 여부를 판단함
    current_bytes=0 # 기존 로그가 없을 때는 0바이트로 처리함

    if [ -f "$log_file" ]; then # 기존 monitor.log가 있을 때만 파일 크기를 읽음
        current_bytes="$(stat -c '%s' "$log_file")" # Ubuntu stat 형식으로 현재 로그 크기 계산함
    fi

    if [ $((current_bytes + next_line_bytes)) -le "$max_log_bytes" ]; then # 이번 기록 후에도 10MB 이하이면 회전하지 않음
        return
    fi

    rm -f "$log_file.$max_backup_count" # 가장 오래된 백업을 먼저 지워 총 파일 수를 제한함
    backup_index=$((max_backup_count - 1)) # 뒤에서 앞으로 이동해야 덮어쓰기를 피할 수 있음
    while [ "$backup_index" -ge 1 ]; do # monitor.log.8 -> .9 순서로 오래된 로그 번호를 밀어냄
        if [ -f "$log_file.$backup_index" ]; then
            mv "$log_file.$backup_index" "$log_file.$((backup_index + 1))"
        fi
        backup_index=$((backup_index - 1)) # 다음 낮은 번호 백업을 처리함
    done

    if [ -f "$log_file" ]; then # 현재 로그를 첫 번째 백업으로 이동해 새 monitor.log를 비움
        mv "$log_file" "$log_file.1"
    fi
}

echo "====== SYSTEM MONITOR RESULT ======"
echo
echo "[HEALTH CHECK]"

agent_pid="$(find_agent_pid)" # 제공 앱이 실제 실행 중인지 PID로 확인함
if [ -z "$agent_pid" ]; then # PID가 없으면 관제 대상 자체가 없으므로 실패 종료함
    echo "Checking process 'agent-app/agent-app-linux-arm64'... [FAIL]"
    exit 1
fi
echo "Checking process 'agent-app/agent-app-linux-arm64'... [OK] (PID: $agent_pid)"

if check_port_listen; then # 15034 TCP LISTEN 상태를 확인해 앱 접근 가능성을 검증함
    echo "Checking port $agent_port... [OK]"
else
    echo "Checking port $agent_port... [FAIL]"
    exit 1
fi

echo
echo "[SECURITY CHECK]"
print_firewall_status # 방화벽 비활성은 경고만 출력하고 리소스 수집은 계속함

cpu_usage="$(collect_cpu_usage)" # /proc/stat 기반 전체 CPU 사용률 계산함
mem_usage="$(collect_mem_usage)" # /proc/meminfo 기반 메모리 사용률 계산함
disk_used="$(collect_disk_usage)" # 루트 파티션 디스크 사용률 계산함

echo
echo "[RESOURCE MONITORING]"
echo "CPU Usage : $cpu_usage%"
echo "MEM Usage : $mem_usage%"
echo "DISK Used : $disk_used%"
echo

print_threshold_warning "CPU" "$cpu_usage" "$cpu_limit" "%" # CPU 임계값 초과 시 경고만 출력함
print_threshold_warning "MEM" "$mem_usage" "$mem_limit" "%" # 메모리 임계값 초과 시 경고만 출력함
print_threshold_warning "DISK_USED" "$disk_used" "$disk_limit" "%" # 디스크 임계값 초과 시 경고만 출력함

timestamp="$(date '+%Y-%m-%d %H:%M:%S')" # 로그 포맷에 맞춘 현재 시각 생성함
log_line="[$timestamp] PID:$agent_pid CPU:$cpu_usage% MEM:$mem_usage% DISK_USED:$disk_used%" # 과제 지정 형식으로 한 줄 로그 구성함
rotate_logs_if_needed "$((${#log_line} + 1))" # 기록 전에 크기 초과가 예상되면 로그를 먼저 회전함

if printf '%s\n' "$log_line" >> "$log_file"; then # monitor.log에 누적 기록하고 성공 여부를 확인함
    echo
    echo "[INFO] Log appended: $log_file"
else
    echo
    echo "[ERROR] Failed to write log: $log_file"
    exit 1
fi
