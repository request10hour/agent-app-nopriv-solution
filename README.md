# 시스템 관제 자동화 스크립트 개발 수행 내역서

## 0. 실제 수행 환경 요약

OrbStack Docker 환경에서 새 컨테이너와 새 마운트 폴더를 만들어 처음부터 다시 수행했다.

명령어 블록은 각 줄의 의도를 바로 볼 수 있도록 inline 주석을 유지했다.
출력 결과 블록은 실제 출력 형태를 보존하기 위해 주석을 넣지 않고, 블록 아래에 설명을 분리했다.

```text
container: agent-ubuntu2404-nopriv
image: ubuntu:24.04
mount: /Users/10hour0574/agent-app-nopriv-solution -> /workspace/agent-app-solution
port mapping: 20022->20022/tcp, 15034->15034/tcp
```

설명:
- `agent-ubuntu2404-nopriv` 컨테이너에서 과제를 수행했다.
- 제공 앱 실행을 위해 Ubuntu 24.04 이미지를 사용했다.
- 호스트 제출 폴더를 컨테이너의 `/workspace/agent-app-solution`으로 마운트했다.
- SSH 포트 20022와 앱 포트 15034를 호스트에서도 확인할 수 있게 매핑했다.

`--privileged`는 사용하지 않았다. UFW가 컨테이너 내부의 nftables/iptables 규칙을 적용할 수 있도록 필요한 capability만 부여했다.

```text
Privileged=false
CapAdd=["CAP_NET_ADMIN","CAP_NET_RAW"]
SecurityOpt=null
```

설명:
- 전체 privileged 권한은 주지 않았다.
- UFW 네트워크 규칙 적용에 필요한 `NET_ADMIN`, `NET_RAW` capability만 추가했다.
- 별도 security option은 추가하지 않았다.

컨테이너 생성 명령:

```bash
docker run --name agent-ubuntu2404-nopriv \ # 새 컨테이너 이름을 agent-ubuntu2404-nopriv로 지정함
  --cap-add=NET_ADMIN \ # UFW가 네트워크 방화벽 규칙을 설정할 수 있게 권한 부여함
  --cap-add=NET_RAW \ # UFW와 네트워크 상태 확인에 필요한 raw socket 권한 부여함
  -p 20022:20022 \ # 호스트 20022 포트를 컨테이너 SSH 20022 포트로 연결함
  -p 15034:15034 \ # 호스트 15034 포트를 컨테이너 앱 15034 포트로 연결함
  -v /Users/10hour0574/agent-app-nopriv-solution:/workspace/agent-app-solution \ # 제출 폴더를 컨테이너 내부로 마운트함
  -d ubuntu:24.04 sleep infinity # Ubuntu 24.04 컨테이너를 백그라운드로 계속 실행함
```

Ubuntu 22.04 컨테이너에서도 먼저 실행을 시도했으나 제공된 `agent-app` 바이너리가 내부 Python shared library 로딩 중 `GLIBC_2.38`을 요구해 실행되지 않았다.

```text
Ubuntu 22.04 glibc: 2.35
실패 원인: /lib/x86_64-linux-gnu/libm.so.6: version `GLIBC_2.38' not found
```

설명:
- Ubuntu 22.04의 glibc는 2.35라 제공 앱이 요구한 `GLIBC_2.38`을 만족하지 못했다.
- 앱 실행 가능성을 우선하기 위해 glibc 2.39가 포함된 Ubuntu 24.04 환경으로 진행했다.

과제 문서의 개발 환경 조건은 `Ubuntu 22.04 LTS 또는 동등 리눅스 환경`이며, 제공 앱 실행을 위해 glibc `2.39`가 포함된 Ubuntu 24.04를 사용했다.

```text
PRETTY_NAME="Ubuntu 24.04.4 LTS"
VERSION_ID="24.04"
VERSION_CODENAME=noble
ldd (Ubuntu GLIBC 2.39-0ubuntu8.7) 2.39
```

설명:
- 실제 수행 환경은 Ubuntu 24.04.4 LTS다.
- `ldd` 출력으로 glibc 2.39가 확인되어 제공 앱 실행 조건을 만족한다.

## 1. 제출 파일 구조

```text
agent-app-nopriv-solution/
  agent-app
  agent-app-linux-arm64
  bin/
    monitor.sh
  docs/
    요구사항_수행_내역서.md
```

설명:
- `agent-app`은 x86_64 Linux용 제공 앱 실행 파일이다.
- `agent-app-linux-arm64`는 ARM64 Linux용 제공 앱 실행 파일이다.
- `bin/monitor.sh`는 시스템 관제 자동화 Bash 스크립트다.
- `docs/요구사항_수행_내역서.md`는 수행 과정과 검증 결과를 정리한 문서다.

## 2. 기본 패키지 설치

```bash
apt-get update # apt 패키지 인덱스를 최신 상태로 갱신함
DEBIAN_FRONTEND=noninteractive apt-get install -y \ # 설치 중 대화형 입력 없이 필요한 패키지를 자동 설치함
  openssh-server ufw acl iproute2 procps cron sudo psmisc binutils # SSH, 방화벽, ACL, 네트워크/프로세스 확인, cron, sudo, 진단 도구 설치함
```

## 3. 환경 변수

```bash
cat >/etc/profile.d/agent-app.sh <<'EOF' # 모든 로그인 셸에서 읽을 앱 환경 변수 파일을 생성함
export AGENT_HOME=/home/agent-admin/agent-app # 앱 홈 디렉토리를 과제 요구 경로로 지정함
export AGENT_PORT=15034 # 앱이 사용할 TCP 포트를 15034로 지정함
export AGENT_UPLOAD_DIR=$AGENT_HOME/upload_files # 업로드 파일 저장 경로를 앱 홈 아래로 지정함
export AGENT_KEY_PATH=$AGENT_HOME/api_keys/t_secret.key # 앱이 읽을 API 키 파일 경로를 지정함
export AGENT_LOG_DIR=/var/log/agent-app # 앱과 모니터링 로그가 기록될 디렉토리를 지정함
EOF # 환경 변수 파일 작성 종료 지점임
chmod 644 /etc/profile.d/agent-app.sh # 모든 사용자가 읽을 수 있고 root만 수정 가능하게 권한 설정함
```

확인 결과:

```text
AGENT_HOME=/home/agent-admin/agent-app
AGENT_KEY_PATH=/home/agent-admin/agent-app/api_keys/t_secret.key
AGENT_LOG_DIR=/var/log/agent-app
AGENT_PORT=15034
AGENT_UPLOAD_DIR=/home/agent-admin/agent-app/upload_files
```

설명:
- 앱 홈, 포트, 업로드 디렉토리, 키 파일, 로그 디렉토리가 과제 요구 경로로 설정되었다.
- `/etc/profile.d/agent-app.sh`를 통해 로그인 셸과 cron 실행 흐름에서 같은 환경 변수를 사용할 수 있게 했다.

## 4. SSH 보안 설정

```bash
sed -i -E 's/^[#[:space:]]*Port[[:space:]]+.*/Port 20022/' /etc/ssh/sshd_config # 기존 Port 설정 줄을 찾아 20022로 변경함
grep -Eq '^Port[[:space:]]+20022' /etc/ssh/sshd_config || echo 'Port 20022' >> /etc/ssh/sshd_config # Port 20022가 없으면 파일 끝에 추가해 누락 방지함

sed -i -E 's/^[#[:space:]]*PermitRootLogin[[:space:]]+.*/PermitRootLogin no/' /etc/ssh/sshd_config # root 원격 접속 설정을 no로 변경함
grep -Eq '^PermitRootLogin[[:space:]]+no' /etc/ssh/sshd_config || echo 'PermitRootLogin no' >> /etc/ssh/sshd_config # PermitRootLogin no가 없으면 파일 끝에 추가함

mkdir -p /run/sshd # sshd 실행에 필요한 런타임 디렉토리를 생성함
sshd -t # sshd 설정 문법 오류가 없는지 검사함
/usr/sbin/sshd # 설정 검증 후 SSH 데몬을 실행함
```

확인 결과:

```text
port 20022
permitrootlogin no
```

설명:
- `sshd -T` 기준 유효 설정에서 SSH 포트가 20022로 적용되었다.
- root 원격 접속은 `PermitRootLogin no`로 차단되었다.

```text
tcp LISTEN 0 128 0.0.0.0:20022 0.0.0.0:* users:(("sshd",pid=4643,fd=3))
tcp LISTEN 0 128 [::]:20022    [::]:*      users:(("sshd",pid=4643,fd=4))
```

설명:
- sshd가 IPv4와 IPv6에서 모두 20022 포트를 LISTEN 중이다.
- 22번 기본 포트가 아니라 과제에서 요구한 20022번으로 서비스 중임을 확인했다.

## 5. 방화벽 설정

UFW를 사용했고 인바운드는 TCP `20022`, TCP `15034`만 허용했다.

```bash
ufw --force reset # 기존 UFW 규칙을 초기화해 이전 설정 영향을 제거함
ufw default deny incoming # 기본 인바운드 정책을 차단으로 설정함
ufw default allow outgoing # 기본 아웃바운드 정책은 허용해 일반 통신을 유지함
ufw allow 20022/tcp # SSH 접속용 20022/tcp만 인바운드 허용함
ufw allow 15034/tcp # 앱 서비스용 15034/tcp만 인바운드 허용함
ufw --force enable # 확인 프롬프트 없이 UFW를 활성화함
```

확인 결과:

```text
Status: active

To                         Action      From
--                         ------      ----
20022/tcp                  ALLOW       Anywhere
15034/tcp                  ALLOW       Anywhere
20022/tcp (v6)             ALLOW       Anywhere (v6)
15034/tcp (v6)             ALLOW       Anywhere (v6)
```

설명:
- UFW가 active 상태다.
- 인바운드는 SSH용 20022/tcp와 앱용 15034/tcp만 허용되어 있다.
- IPv4와 IPv6 규칙 모두 같은 포트만 허용한다.

`monitor.sh`가 `agent-admin` cron에서 UFW 활성 상태를 직접 확인할 수 있도록 `ufw status` 명령만 제한적으로 허용했다.

```bash
printf 'agent-admin ALL=(root) NOPASSWD: /usr/sbin/ufw status\n' >/etc/sudoers.d/agent-monitor-ufw # agent-admin이 비밀번호 없이 ufw status만 실행하도록 sudoers 파일 생성함
chmod 440 /etc/sudoers.d/agent-monitor-ufw # sudoers 파일을 root와 그룹만 읽을 수 있게 제한함
visudo -cf /etc/sudoers.d/agent-monitor-ufw # sudoers 문법 오류 여부를 검증함
```

확인 결과:

```text
-r--r----- 1 root root 54 /etc/sudoers.d/agent-monitor-ufw
Firewall status... [OK] UFW active
```

설명:
- sudoers 파일은 root 소유이며 권한이 제한되어 있다.
- `monitor.sh`가 `agent-admin` 실행 환경에서도 UFW 활성 상태를 확인할 수 있다.

## 6. 계정, 그룹, 권한

```bash
groupadd -f agent-common # 공통 접근 권한을 묶기 위한 agent-common 그룹 생성함
groupadd -f agent-core # 핵심 파일 접근 권한을 묶기 위한 agent-core 그룹 생성함
useradd -m -s /bin/bash agent-admin # 운영/관리 및 cron 실행 계정 agent-admin 생성함
useradd -m -s /bin/bash agent-dev # monitor.sh 작성자 계정 agent-dev 생성함
useradd -m -s /bin/bash agent-test # QA/테스트 계정 agent-test 생성함
usermod -aG agent-common,agent-core agent-admin # agent-admin을 공통 그룹과 핵심 그룹에 추가함
usermod -aG agent-common,agent-core agent-dev # agent-dev를 공통 그룹과 핵심 그룹에 추가함
usermod -aG agent-common agent-test # agent-test는 공통 그룹에만 추가해 핵심 파일 접근을 제한함
```

확인 결과:

```text
uid=1001(agent-admin) gid=1003(agent-admin) groups=1003(agent-admin),1001(agent-common),1002(agent-core)
uid=1002(agent-dev) gid=1004(agent-dev) groups=1004(agent-dev),1001(agent-common),1002(agent-core)
uid=1003(agent-test) gid=1005(agent-test) groups=1005(agent-test),1001(agent-common)
```

설명:
- `agent-admin`과 `agent-dev`는 `agent-common`, `agent-core`에 모두 포함되어 있다.
- `agent-test`는 `agent-common`에만 포함되어 핵심 영역인 `api_keys`, 로그 디렉토리 접근이 제한된다.

디렉토리와 ACL 설정:

```bash
setfacl -m g:agent-common:--x /home/agent-admin # agent-common 사용자가 하위 앱 경로로 진입할 수 있도록 홈 디렉토리에 실행 권한만 부여함

install -d -o agent-admin -g agent-common -m 2750 /home/agent-admin/agent-app # 앱 홈을 agent-admin 소유, agent-common 그룹, setgid 포함 750 권한으로 생성함
install -d -o agent-admin -g agent-core -m 750 /home/agent-admin/agent-app/bin # 실행 스크립트 디렉토리를 agent-core 그룹만 읽고 실행 가능하게 생성함
install -d -o agent-admin -g agent-common -m 2770 /home/agent-admin/agent-app/upload_files # 업로드 디렉토리를 agent-common 그룹이 읽고 쓸 수 있게 생성함
install -d -o agent-admin -g agent-core -m 2770 /home/agent-admin/agent-app/api_keys # 키 디렉토리를 agent-core 그룹만 읽고 쓸 수 있게 생성함
install -d -o agent-admin -g agent-core -m 2770 /var/log/agent-app # 로그 디렉토리를 agent-core 그룹만 읽고 쓸 수 있게 생성함

setfacl -m g:agent-common:rx,o::--- /home/agent-admin/agent-app # 앱 홈에 agent-common 읽기/진입 권한을 부여하고 others 접근 차단함
setfacl -m g:agent-common:rwx,o::--- /home/agent-admin/agent-app/upload_files # 업로드 디렉토리에 agent-common 읽기/쓰기/진입 권한 부여함
setfacl -d -m g:agent-common:rwx,o::--- /home/agent-admin/agent-app/upload_files # 업로드 디렉토리 하위 새 파일에도 agent-common 기본 권한이 상속되게 함

setfacl -m g:agent-core:rwx,o::--- /home/agent-admin/agent-app/api_keys /var/log/agent-app # 키/로그 디렉토리에 agent-core 읽기/쓰기/진입 권한 부여함
setfacl -d -m g:agent-core:rwx,o::--- /home/agent-admin/agent-app/api_keys /var/log/agent-app # 키/로그 하위 새 파일에도 agent-core 기본 권한이 상속되게 함
```

확인 결과:

```text
drwxr-s---+ 1 agent-admin agent-common 64 /home/agent-admin/agent-app
drwxrws---+ 1 agent-admin agent-core   24 /home/agent-admin/agent-app/api_keys
drwxrws---+ 1 agent-admin agent-common  0 /home/agent-admin/agent-app/upload_files
drwxrws---+ 1 agent-admin agent-core   48 /var/log/agent-app
```

설명:
- 앱 홈은 `agent-admin:agent-common`으로 설정되어 공통 그룹 접근 흐름을 제공한다.
- `api_keys`와 `/var/log/agent-app`는 `agent-core` 그룹 전용으로 설정되었다.
- `upload_files`는 `agent-common` 그룹이 읽고 쓸 수 있는 공유 영역이다.
- `s` 비트는 하위 생성 파일/디렉토리에 그룹 상속을 안정적으로 적용하기 위한 설정이다.

```text
# file: /home/agent-admin/agent-app/upload_files
# owner: agent-admin
# group: agent-common
user::rwx
group::rwx
group:agent-common:rwx
mask::rwx
other::---
default:user::rwx
default:group::rwx
default:group:agent-common:rwx
default:mask::rwx
default:other::---

# file: /home/agent-admin/agent-app/api_keys
# owner: agent-admin
# group: agent-core
user::rwx
group::rwx
group:agent-core:rwx
mask::rwx
other::---
default:user::rwx
default:group::rwx
default:group:agent-core:rwx
default:mask::rwx
default:other::---

# file: /var/log/agent-app
# owner: agent-admin
# group: agent-core
user::rwx
group::rwx
group:agent-core:rwx
mask::rwx
other::---
default:user::rwx
default:group::rwx
default:group:agent-core:rwx
default:mask::rwx
default:other::---
```

설명:
- `getfacl` 출력에서 `other::---`가 확인되어 기타 사용자는 접근할 수 없다.
- `upload_files`는 `agent-common`의 읽기/쓰기/진입 권한과 기본 ACL이 설정되어 있다.
- `api_keys`와 `/var/log/agent-app`는 `agent-core`의 읽기/쓰기/진입 권한과 기본 ACL이 설정되어 있다.

## 7. 앱과 monitor.sh 배치

```bash
cp /workspace/agent-app-solution/agent-app /home/agent-admin/agent-app/agent-app # 제출 폴더의 앱 바이너리를 실제 앱 홈으로 복사함
cp /workspace/agent-app-solution/bin/monitor.sh /home/agent-admin/agent-app/bin/monitor.sh # 작성한 monitor.sh를 앱 홈의 bin 디렉토리로 복사함

chown agent-admin:agent-core /home/agent-admin/agent-app/agent-app # 앱 실행 파일 소유자를 agent-admin, 그룹을 agent-core로 설정함
chmod 750 /home/agent-admin/agent-app/agent-app # 앱 실행 파일을 소유자 rwx, 그룹 rx, 기타 접근 불가로 설정함

chown agent-dev:agent-core /home/agent-admin/agent-app/bin/monitor.sh # monitor.sh 소유자를 agent-dev, 그룹을 agent-core로 설정해 요구사항을 만족함
chmod 750 /home/agent-admin/agent-app/bin/monitor.sh # monitor.sh를 소유자 rwx, 그룹 rx, 기타 접근 불가로 설정함
```

키 파일:

```bash
printf 'agent_api_key_test\n' >/home/agent-admin/agent-app/api_keys/t_secret.key # 앱이 요구하는 API 키 문자열을 한 줄로 생성함
chown agent-admin:agent-core /home/agent-admin/agent-app/api_keys/t_secret.key # 키 파일 소유자를 agent-admin, 그룹을 agent-core로 설정함
chmod 640 /home/agent-admin/agent-app/api_keys/t_secret.key # 키 파일을 소유자 읽기/쓰기, 그룹 읽기, 기타 접근 불가로 설정함
```

확인 결과:

```text
-rwxr-x--- 1 agent-admin agent-core 7926296 /home/agent-admin/agent-app/agent-app
-rw-r-----+ 1 agent-admin agent-core      19 /home/agent-admin/agent-app/api_keys/t_secret.key
-rwxr-x--- 1 agent-dev   agent-core    9655 /home/agent-admin/agent-app/bin/monitor.sh
```

설명:
- 앱 실행 파일은 `agent-admin:agent-core`, 권한 `750`으로 배치되었다.
- 키 파일은 `agent-admin:agent-core`, 권한 `640`으로 배치되어 핵심 그룹만 읽을 수 있다.
- `monitor.sh`는 요구사항대로 `agent-dev:agent-core`, 권한 `750`으로 배치되었다.

## 8. 앱 실행 확인

`agent-admin` 일반 계정으로 실행했다.

```bash
runuser -u agent-admin -- bash -lc '. /etc/profile.d/agent-app.sh; cd "$AGENT_HOME"; nohup ./agent-app > /tmp/agent-app.boot.log 2>&1 &' # agent-admin 계정으로 환경 변수를 읽고 앱 홈에서 앱을 백그라운드 실행함
```

확인 결과:

```text
>>> Starting Agent Boot Sequence...
[1/5] Checking User Account               [OK]
 ... Running as service user 'agent-admin' (uid=1001)
[2/5] Verifying Environment Variables     [OK]
 ... All required Envs correct
[3/5] Checking Required Files             [OK]
 ... Verified 'secret.key' with correct key string.
[4/5] Checking Port Availability          [OK]
 ... Port 15034 is available.
[5/5] Verifying Log Permission            [OK]
 ... Log directory is writable: /var/log/agent-app
------------------------------------------------------------
All Boot Checks Passed!
Agent READY
```

설명:
- 앱이 `agent-admin` 일반 계정으로 실행되었다.
- 사용자, 환경 변수, 키 파일, 포트, 로그 권한의 5단계 Boot Sequence가 모두 `[OK]`로 통과했다.
- 마지막에 `Agent READY`가 출력되어 앱이 정상 준비 상태에 도달했다.

```text
tcp LISTEN 0 1 0.0.0.0:15034 0.0.0.0:*
```

설명:
- 앱이 `0.0.0.0:15034`에서 LISTEN 중이다.
- 외부 인터페이스에서 15034 포트로 접근 가능한 상태다.

## 9. monitor.sh 동작

구현 항목:

- 프로세스 헬스체크: `agent-app` 또는 `agent-app-linux-arm64` 실행 여부 확인, 실패 시 `exit 1`
- 포트 헬스체크: TCP `15034` LISTEN 여부 확인, 실패 시 `exit 1`
- 방화벽 점검: UFW/firewalld 활성 상태 확인, 비활성 시 `[WARNING]` 출력 후 계속 진행
- CPU/MEM/DISK 사용률 수집
- CPU `> 20%`, MEM `> 10%`, DISK_USED `> 80%` 경고
- `/var/log/agent-app/monitor.log`에 지정 포맷으로 누적
- `monitor.log` 10MB 기준 회전, 현재 파일 포함 최대 10개 유지

직접 실행 확인:

```text
====== SYSTEM MONITOR RESULT ======

[HEALTH CHECK]
Checking process 'agent-app/agent-app-linux-arm64'... [OK] (PID: 4925)
Checking port 15034... [OK]

[SECURITY CHECK]
Firewall status... [OK] UFW active

[RESOURCE MONITORING]
CPU Usage : 4.6%
MEM Usage : 5.5%
DISK Used : 1%

[INFO] Log appended: /var/log/agent-app/monitor.log
```

설명:
- `monitor.sh`가 앱 프로세스와 15034 포트 상태를 정상으로 확인했다.
- UFW 활성 상태도 정상으로 확인했다.
- CPU, 메모리, 디스크 사용률을 수집했고, 결과를 `monitor.log`에 누적했다.

로그 확인:

```text
[2026-05-19 14:53:23] PID:4925 CPU:4.6% MEM:5.5% DISK_USED:1%
```

설명:
- 로그는 `[YYYY-MM-DD HH:MM:SS] PID:... CPU:..% MEM:..% DISK_USED:..%` 형식으로 저장되었다.
- 과제에서 요구한 필드와 순서를 만족한다.

## 10. cron 자동 실행

```bash
service cron start # cron 데몬을 시작해 예약 작업 실행 환경을 활성화함
crontab -u agent-admin - <<'EOF' # agent-admin 계정의 crontab을 표준 입력으로 등록함
* * * * * . /etc/profile.d/agent-app.sh; /home/agent-admin/agent-app/bin/monitor.sh >/tmp/agent-monitor-cron.out 2>&1 # 매분 환경 변수를 읽고 monitor.sh를 실행하며 콘솔 출력은 임시 파일에 저장함
EOF # crontab 입력 종료 지점임
```

등록 확인:

```text
* * * * * . /etc/profile.d/agent-app.sh; /home/agent-admin/agent-app/bin/monitor.sh >/tmp/agent-monitor-cron.out 2>&1
```

설명:
- `agent-admin` 계정의 crontab에 매분 실행 작업이 등록되었다.
- cron 환경에서도 앱 환경 변수를 읽도록 `/etc/profile.d/agent-app.sh`를 먼저 source한다.

자동 실행 확인:

```text
before=1
after=2
```

설명:
- cron 실행 전 `monitor.log` 라인 수가 1개였다.
- 1분 경과 후 라인 수가 2개로 증가해 자동 실행과 로그 누적이 확인되었다.

최근 로그:

```text
[2026-05-19 14:53:23] PID:4925 CPU:4.6% MEM:5.5% DISK_USED:1%
[2026-05-19 14:54:02] PID:4925 CPU:0.7% MEM:3.9% DISK_USED:1%
```

설명:
- 첫 번째 라인은 직접 실행으로 누적된 로그다.
- 두 번째 라인은 cron 매분 실행으로 자동 누적된 로그다.

cron 출력:

```text
====== SYSTEM MONITOR RESULT ======

[HEALTH CHECK]
Checking process 'agent-app/agent-app-linux-arm64'... [OK] (PID: 4925)
Checking port 15034... [OK]

[SECURITY CHECK]
Firewall status... [OK] UFW active

[RESOURCE MONITORING]
CPU Usage : 0.7%
MEM Usage : 3.9%
DISK Used : 1%

[INFO] Log appended: /var/log/agent-app/monitor.log
```

설명:
- cron이 실행한 `monitor.sh`도 직접 실행과 동일하게 프로세스, 포트, 방화벽, 자원 사용률을 확인했다.
- 실행 결과가 `/var/log/agent-app/monitor.log`에 정상 누적되었다.

## 11. 필수 증거 체크리스트

- SSH 포트 20022 설정 확인: 완료
- Root 원격 접속 차단 확인: 완료
- UFW 활성화 및 20022/tcp, 15034/tcp만 허용 확인: 완료
- 계정/그룹 생성 확인: 완료
- 디렉토리/권한/ACL 확인: 완료
- 앱 Boot Sequence 5단계 `[OK]` 및 `Agent READY` 확인: 완료
- 앱 `0.0.0.0:15034` LISTEN 확인: 완료
- `monitor.sh` 실행 결과 확인: 완료
- `/var/log/agent-app/monitor.log` 누적 기록 확인: 완료
- `agent-admin` crontab 매분 실행 등록 및 1분 후 로그 증가 확인: 완료

## 12. 시간 복잡도

- 프로세스/포트 확인: `O(P + S)`
- 리소스 수집: `O(1)`
- 로그 회전: 백업 파일 최대 9개만 이동하므로 `O(1)`
