#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────
# AWS 리소스 연결 상태를 점검해 /var/www/html/status.json 으로 쓴다.
# systemd timer(codyssey-status.timer)가 30초마다 실행한다.
#
# AWS 액세스 키를 쓰지 않는다. 인스턴스 메타데이터(IMDSv2)와
# 서버 안에서 직접 해 본 요청 결과만으로 판단한다.
#   ok   : 정상            warn : 동작하지만 확인 필요            fail : 연결 실패
# ─────────────────────────────────────────────────────────────────────
set -u

OUT=${1:-/var/www/html/status.json}

# 내가 만든 리소스 (다르면 warn)
EXPECT_VPC=vpc-06b22e99721dd8a07
EXPECT_SUBNET=subnet-0084c26df7a4750f8
EXPECT_SG=codyssey-sg
EXPECT_EIP=3.37.156.5

IMDS=http://169.254.169.254/latest
TOKEN=$(curl -s -m 2 -X PUT "$IMDS/api/token" -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)
md() { [ -n "$TOKEN" ] && curl -s -f -m 2 -H "X-aws-ec2-metadata-token: $TOKEN" "$IMDS/meta-data/$1" 2>/dev/null || true; }

esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n\r\t' '   '; }
CHECKS=()
add() { CHECKS+=("{\"id\":\"$1\",\"status\":\"$2\",\"title\":\"$(esc "$3")\",\"detail\":\"$(esc "$4")\"}"); }

# ── EC2 (IMDS 응답 + 부하) ──────────────────────────────────────────
INSTANCE_ID=$(md instance-id)
if [ -z "$INSTANCE_ID" ]; then
  add ec2 fail "EC2 인스턴스" "IMDS 응답 없음"
else
  TYPE=$(md instance-type); AZ=$(md placement/availability-zone)
  LOAD=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null || echo 0)
  CPUS=$(nproc 2>/dev/null || echo 1)
  MEM=$(awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{if(t)printf "%d",(t-a)*100/t; else print 0}' /proc/meminfo 2>/dev/null)
  ST=ok
  awk -v l="$LOAD" -v c="$CPUS" 'BEGIN{exit !(l>c*1.5)}' && ST=warn
  [ "${MEM:-0}" -ge 90 ] && ST=warn
  add ec2 $ST "EC2 인스턴스" "$INSTANCE_ID · $TYPE · $AZ · load $LOAD · mem ${MEM}%"
fi

# ── VPC / Subnet (ENI가 붙은 네트워크) ──────────────────────────────
MAC=$(md mac)
VPC=""; SUBNET=""
if [ -n "$MAC" ]; then
  VPC=$(md "network/interfaces/macs/$MAC/vpc-id")
  VPC_CIDR=$(md "network/interfaces/macs/$MAC/vpc-ipv4-cidr-block")
  SUBNET=$(md "network/interfaces/macs/$MAC/subnet-id")
  SUBNET_CIDR=$(md "network/interfaces/macs/$MAC/subnet-ipv4-cidr-block")
  PRIV_IP=$(md local-ipv4)
fi
if   [ -z "$VPC" ];              then add vpc fail "VPC" "VPC 정보 없음"
elif [ "$VPC" = "$EXPECT_VPC" ]; then add vpc ok   "VPC" "$VPC · $VPC_CIDR"
else                                  add vpc warn "VPC" "$VPC (예상: $EXPECT_VPC)"; fi

if   [ -z "$SUBNET" ];                 then add subnet fail "Public Subnet" "서브넷 정보 없음"
elif [ "$SUBNET" = "$EXPECT_SUBNET" ]; then add subnet ok   "Public Subnet" "$SUBNET · $SUBNET_CIDR · 사설 IP $PRIV_IP"
else                                        add subnet warn "Public Subnet" "$SUBNET (예상: $EXPECT_SUBNET)"; fi

# ── Security Group (붙어 있는 SG 이름) ──────────────────────────────
SGS=$(md security-groups | tr '\n' ' ' | sed 's/ *$//')
if   [ -z "$SGS" ]; then add sg fail "Security Group" "SG 정보 없음"
elif [ "$SGS" = "$EXPECT_SG" ]; then add sg ok "Security Group" "$SGS · 80 ← 0.0.0.0/0, 22 ← 내 IP/32"
elif printf '%s' "$SGS" | grep -qw "$EXPECT_SG"; then add sg warn "Security Group" "$SGS (예상 외 SG가 함께 붙어 있음)"
else add sg warn "Security Group" "$SGS (예상: $EXPECT_SG)"; fi

# ── Elastic IP ──────────────────────────────────────────────────────
PUB=$(md public-ipv4)
if   [ -z "$PUB" ];              then add eip fail "Elastic IP" "퍼블릭 IP 없음 → 외부에서 접속할 주소가 없다"
elif [ "$PUB" = "$EXPECT_EIP" ]; then add eip ok   "Elastic IP" "$PUB (codyssey-ip)"
else                                  add eip warn "Elastic IP" "$PUB (예상: $EXPECT_EIP)"; fi

# ── 아웃바운드 (Route Table 0.0.0.0/0 → IGW) ────────────────────────
R=$(curl -s -o /dev/null -m 5 -w '%{http_code} %{time_total}' https://example.com 2>/dev/null || true)
CODE=${R%% *}; SEC=$(printf '%.2f' "${R##* }" 2>/dev/null || echo "${R##* }")
if [ "$CODE" = "200" ]; then
  if awk -v s="$SEC" 'BEGIN{exit !(s>2)}'; then add outbound warn "아웃바운드 (RT → IGW)" "example.com 200 · ${SEC}s (느림)"
  else add outbound ok "아웃바운드 (RT → IGW)" "example.com 200 · ${SEC}s"; fi
else
  IPCODE=$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://1.1.1.1 2>/dev/null || true)
  if [ -n "$IPCODE" ] && [ "$IPCODE" != "000" ]; then
    add outbound warn "아웃바운드 (RT → IGW)" "IP로는 나가지만 example.com 실패 → DNS 확인"
  else
    add outbound fail "아웃바운드 (RT → IGW)" "인터넷으로 나갈 수 없음 → Route Table/IGW 확인"
  fi
fi

# ── 웹 서버 (/health) ───────────────────────────────────────────────
H=$(curl -s -m 3 http://localhost/health 2>/dev/null | tr -d '\r\n' || true)
if systemctl is-active --quiet nginx 2>/dev/null; then
  SERVER="nginx (host) $(nginx -v 2>&1 | sed 's/.*nginx\///')"
elif command -v docker >/dev/null 2>&1 && [ -n "$(docker ps -q --filter name=^web$ 2>/dev/null)" ]; then
  SERVER="docker: $(docker ps --filter name=^web$ --format '{{.Image}} · {{.Status}}')"
else
  SERVER="웹 서버 프로세스 확인 불가"
fi
if [ "$H" = "OK" ]; then add web ok "웹 서버" "$SERVER · localhost/health → OK"
else add web fail "웹 서버" "$SERVER · localhost/health 응답 없음"; fi

# ── EBS (루트 볼륨 사용량) ──────────────────────────────────────────
DF=$(df -Ph / 2>/dev/null | awk 'NR==2{print $5" "$2}')
USE=${DF%%%*}; SIZE=${DF##* }
if   [ -z "$DF" ];        then add ebs fail "EBS 루트 볼륨" "df 실패"
elif [ "$USE" -ge 90 ];   then add ebs fail "EBS 루트 볼륨" "${USE}% 사용 / ${SIZE}"
elif [ "$USE" -ge 80 ];   then add ebs warn "EBS 루트 볼륨" "${USE}% 사용 / ${SIZE}"
else                           add ebs ok   "EBS 루트 볼륨" "${USE}% 사용 / ${SIZE}"; fi

# ── 쓰기 (원자적으로 교체) ──────────────────────────────────────────
JOINED=$(IFS=,; echo "${CHECKS[*]}")
TMP=$(mktemp)
printf '{"updated_at":"%s","updated_epoch":%s,"checks":[%s]}\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(date +%s)" "$JOINED" > "$TMP"
chmod 644 "$TMP"
mv "$TMP" "$OUT"
