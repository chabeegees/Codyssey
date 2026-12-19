# 내가 만든 웹사이트를 인터넷에 올려 누구나 쓰게 하기

> 클라우드와 AI API 미션 — AWS VPC · EC2 · Security Group · IAM 최소권한

## 제출물

| 요구 결과물 | 파일 | 상태 |
|---|---|---|
| 아키텍처 다이어그램 | [docs/architecture.png](docs/architecture.png) | 완료 |
| 웹 서비스 외부 접속 증빙 | 본 문서 [3장](#3-외부-접속-검증-방식-b) + [assets/](assets/) 스크린샷 | 완료 |
| 트러블슈팅 보고서 | [docs/troubleshooting.md](docs/troubleshooting.md) | 4건 완료 |
| 리소스 정리 체크리스트 | [docs/cleanup-checklist.md](docs/cleanup-checklist.md) | ⏳ 실습 종료 후 |

남은 단계의 명령은 [scripts/mission_commands.sh](scripts/mission_commands.sh)에 실제 리소스 ID로 정리했다.

---

## 1. 개요

로컬에서만 돌던 웹 서버를 AWS에 올려 **인터넷 누구나 접속**할 수 있게 하되,
**필요한 경로만 열고 필요한 권한만 주는** 환경을 만드는 것이 목표다.

![architecture](docs/architecture.png)

```
B3-1/
├── README.md
├── docs/
│   ├── architecture.png          # 아키텍처 다이어그램
│   ├── troubleshooting.md        # 증상→가설→검증→조치→결과→재발방지
│   └── cleanup-checklist.md      # 리소스 정리 체크리스트 + 근거
├── iam/
│   └── least-privilege-policy.json   # codyssey-iam에 붙인 정책 codyssey-role 원문
├── web/
│   ├── index.html                # "/" AWS 연결 상태 페이지 (status.json을 10초마다 읽음)
│   ├── nginx-default.conf        # 호스트 nginx: "/" + "/health"(200 "OK") + status.json
│   ├── Caddyfile                 # 보너스 Docker(Caddy) 설정
│   └── status/                   # EC2 안 수집기: 스크립트 + systemd service/timer (30초)
├── scripts/
│   └── mission_commands.sh       # 남은 단계 명령 모음
└── assets/                       # 스크린샷
```

---

## 2. 구성한 리소스

모든 리소스는 서울 리전(`ap-northeast-2`)에 있다.

| 구분 | 이름 | ID / 값 |
|---|---|---|
| IAM 사용자 | `codyssey-iam` | 정책 `codyssey-role` 1개만 연결 (AdministratorAccess 없음) |
| VPC | `codyssey-vpc` | `vpc-06b22e99721dd8a07` · 10.0.0.0/24 |
| Public Subnet | `codyssey-public-subnet` | `subnet-0084c26df7a4750f8` · 10.0.0.0/26 · 2a · 퍼블릭 IP 자동 할당 ON |
| Private Subnet | `codyssey-private-subnet` | `subnet-09d9fcb8a23c2b884` · 10.0.0.128/26 · 2b (인스턴스 없음, 과제 필수 아님) |
| Internet Gateway | `codyssey-ig` | `igw-011d62c89081601b3` · VPC에 attached |
| Route Table (Public) | `codyssey-rt-public` | `rtb-0db1a163ef545d46e` · `0.0.0.0/0 → igw` · Public Subnet 연결 |
| Route Table (Main) | `codyssey-rt-default` | `rtb-03318c9c25ecbcebc` · local만 · Private Subnet 연결 |
| Security Group | `codyssey-sg` | `sg-0b94646a9ea1ef8f0` · 80 ← 0.0.0.0/0, 22 ← 내 IP/32 |
| EC2 | `codyssey-ec2` | `i-059519a1dd31561f5` · t3.micro · 사설 IP 10.0.0.46 |
| AMI | Ubuntu 26.04 LTS | `ami-061e01452fc3cd145` (Canonical) |
| EBS | 루트 볼륨 | `vol-0dedd3fd4b114b43e` · gp3 8GiB · DeleteOnTermination=true |
| Elastic IP | `codyssey-ip` | **3.37.156.5** (`eipalloc-0347dc7a9d1127ca1`) → EC2에 연결 |
| 키페어 | `codyssey-key` | ed25519 · 로컬 `~/.ssh/codyssey-key.pem` |
| 기타 | IMDSv2 · CPU 크레딧 | `HttpTokens=required` · `standard` |
| 웹 서버 | 현재 Docker | `caddy:2-alpine` 컨테이너 (처음엔 호스트 nginx 1.28.3으로 필수 검증 후 전환) |

> **CPU 크레딧 standard:** t3는 기본이 unlimited라 크레딧을 다 쓰면 초과분이 과금된다. standard는 크레딧이 바닥나면 느려질 뿐 추가 과금이 없어서 실습용으로 standard로 맞췄다.

---

## 3. 외부 접속 검증 (방식 B)

| 항목 | 값 |
|---|---|
| **선택 방식** | **(B) `GET http://<퍼블릭IP>/health` 호출** |
| 접속 정보 | `http://3.37.156.5/health` |
| 기대 응답 | `HTTP/1.1 200 OK` + 본문 `OK` |

**방식 B를 고른 이유:** 브라우저 화면은 "보였다"는 주관적 증거지만, `/health`는 **상태코드(200)와 고정 본문(OK)** 이라
사람이든 스크립트든 같은 기준으로 판정할 수 있다. 로드밸런서·모니터링이 서버 생존을 확인하는 방식과도 같다.

### 상태 페이지 (`http://3.37.156.5/`)

`/`에는 내가 만든 AWS 리소스의 연결 상태를 보여 주는 페이지를 띄웠다. 단순화한 아키텍처 위에 리소스별 불빛이 켜진다
(초록 = 정상, 주황·노랑 = 주의, 빨강 = 연결 실패).

| 구성 | 역할 |
|---|---|
| [web/status/codyssey-status.sh](web/status/codyssey-status.sh) | EC2 안에서 30초마다 실행. IMDSv2로 VPC·Subnet·SG·EIP를 예상값과 대조하고, 아웃바운드(example.com)·`localhost/health`·디스크 사용량을 직접 확인해 `status.json`을 쓴다. **AWS 액세스 키를 쓰지 않는다** |
| [web/index.html](web/index.html) | 브라우저가 10초마다 `/health`와 `/status.json`을 읽어 불빛을 갱신. 페이지가 열렸다는 것 자체가 Internet → IGW → SG → 웹 서버 경로가 동작한다는 증거 |

```bash
# [Mac] 외부에서 호출 (호스트 nginx 단계)
$ curl -i http://3.37.156.5/health
HTTP/1.1 200 OK
Server: nginx/1.28.3 (Ubuntu)
Date: Sat, 19 Dec 2026 11:49:09 GMT
Content-Type: text/plain
Content-Length: 3
Connection: keep-alive

OK
```

**교차 검증 — 요청이 정말 인터넷을 거쳐 왔는가:**

```bash
$ ssh -i ~/.ssh/codyssey-key.pem ubuntu@3.37.156.5 'sudo tail -n 2 /var/log/nginx/health.log'
::1 - - [19/Dec/2026:11:49:03 +0000] "GET /health HTTP/1.1" 200 3 "-" "curl/8.18.0"
121.135.xx.xx - - [19/Dec/2026:11:49:09 +0000] "GET /health HTTP/1.1" 200 3 "-" "curl/8.7.1"
```

> 첫 줄(`::1`)은 서버 안에서 보낸 요청, 둘째 줄은 내 PC에서 보낸 요청이다. 출발지가 `checkip.amazonaws.com`으로 확인한 **내 공인 IP와 같다.**
> → 내 PC → 인터넷 → IGW → Route Table → Subnet → SG → nginx 경로가 실제로 동작했다.

**브라우저 접속 결과** (현재 웹 서버는 보너스 2의 Caddy 컨테이너. `/health`의 판정 기준은 같다)

![외부 /health 호출 결과](assets/health-external.png)
![상태 페이지 — 모든 연결 정상](assets/status-page.png)

---

## 4. 요구사항 체크리스트

체크된 항목은 CLI 조회로 직접 확인했다.

**네트워크**
- [x] VPC 1개 (`codyssey-vpc`, 10.0.0.0/24)
- [x] Public Subnet 1개 (`codyssey-public-subnet`, 10.0.0.0/26)
- [x] Internet Gateway VPC에 attached
- [x] Public Subnet의 Route Table에 `0.0.0.0/0 → IGW`
- [x] 인스턴스에서 아웃바운드 `curl https://example.com` 성공

**컴퓨트 / 웹 서버**
- [x] Public Subnet에 EC2 1대 (running)
- [x] SSH 접속
- [x] nginx 설치 및 active
- [x] 인스턴스 내부 `curl http://localhost` → 200

**보안**
- [x] SG 인바운드 80 ← 0.0.0.0/0
- [x] SG 인바운드 22 ← 내 IP/32
- [x] 0.0.0.0/0 전체 포트 허용 규칙 없음
- [x] IAM 사용자 1개, EC2/VPC/SG 범위로 제한, AdministratorAccess 없음
- [x] 최소권한 음성 테스트 (S3 거부 / 타 리전 거부)

**검증 / 운영**
- [x] 외부 접속 검증 (방식 B)
- [x] 트러블슈팅 1건 이상 기록
- [ ] 리소스 정리 및 체크리스트 근거 기록

---

## 5. 수행 로그 & 검증

### 5-1. IAM 최소권한

정책 원문: [iam/least-privilege-policy.json](iam/least-privilege-policy.json) (AWS의 `codyssey-role` v1과 동일)

| 설계 포인트 | 내용 | 이유 |
|---|---|---|
| 서비스 범위 | `ec2:*`가 아니라 VPC/Subnet/IGW/RT/SG/Instance/KeyPair/EIP 관련 **개별 액션만** 나열 | 실습에 쓰지 않는 액션(스냅샷 공유, AMI 공개 등)까지 열지 않기 위함 |
| 리전 제한 | 모든 EC2 액션에 `aws:RequestedRegion = ap-northeast-2` 조건 | 다른 리전에 실수로 만든 "안 보이는 과금 리소스" 차단 |
| 조회 권한 | `ec2:Describe*` | 조회는 쓰기보다 위험도가 낮고, 진단에 필수 |
| 진단 권한 | `sts:DecodeAuthorizationMessage` | 권한 오류 시 어떤 액션이 막혔는지 해독 |
| 미포함 | S3, RDS, IAM, AdministratorAccess | 과제와 무관 |

```bash
$ aws sts get-caller-identity --profile codyssey
AWS: 7991****5792 arn:aws:iam::7991****5792:user/codyssey-iam

# 거부돼야 정상
$ aws s3 ls
An error occurred (AccessDenied) when calling the ListBuckets operation: User: arn:aws:iam::7991****5792:user/codyssey-iam
is not authorized to perform: s3:ListAllMyBuckets because no identity-based policy allows the s3:ListAllMyBuckets action

$ aws ec2 describe-vpcs --region us-east-1
An error occurred (UnauthorizedOperation) when calling the DescribeVpcs operation: You are not authorized to perform this operation. ...

# 허용돼야 정상
$ aws ec2 describe-vpcs --query 'Vpcs[].VpcId'
[
    "vpc-06b22e99721dd8a07"
]
```

> **관찰:** 같은 `describe-vpcs`도 서울은 성공, 버지니아(us-east-1)는 거부됐다. 정책의 리전 조건이 실제로 동작한다.

### 5-2. Route Table

```bash
$ aws ec2 describe-route-tables --route-table-ids rtb-0db1a163ef545d46e \
    --query 'RouteTables[0].Routes[].{Dest:DestinationCidrBlock,Target:GatewayId,State:State}' --output table
+--------------+---------+-------------------------+
|     Dest     |  State  |         Target          |
+--------------+---------+-------------------------+
|  10.0.0.0/24 |  active |  local                  |
|  0.0.0.0/0   |  active |  igw-011d62c89081601b3  |
+--------------+---------+-------------------------+
```

| 경로 | 의미 |
|---|---|
| `10.0.0.0/24 → local` | VPC 내부 통신. VPC 생성 시 자동으로 생기며 삭제 불가 |
| `0.0.0.0/0 → igw` | 그 외 모든 목적지(=인터넷)는 IGW로. **이 한 줄이 서브넷을 "퍼블릭"으로 만든다** |

> Private Subnet은 Main RT(`codyssey-rt-default`)에 연결돼 있고 이 RT에는 local 경로만 있다.
> 그래서 이름이 아니라 **라우팅 테이블 내용** 때문에 인터넷과 차단된다.
> IGW 경로를 Main RT가 아닌 전용 RT에 넣은 이유: Main RT는 명시적 연결이 없는 모든 서브넷에 자동 적용되므로, 거기에 IGW 경로를 넣으면 새로 만드는 서브넷까지 퍼블릭이 된다.

### 5-3. Security Group

```bash
$ aws ec2 describe-security-group-rules --filters Name=group-id,Values=sg-0b94646a9ea1ef8f0 \
    --query 'SecurityGroupRules[].{Egress:IsEgress,Proto:IpProtocol,From:FromPort,To:ToPort,Cidr:CidrIpv4}' --output table
+--------------------+---------+-------+--------+------+
|        Cidr        | Egress  | From  | Proto  | To   |
+--------------------+---------+-------+--------+------+
|  0.0.0.0/0         |  False  |  80   |  tcp   |  80  |
|  121.135.xx.xx/32  |  False  |  22   |  tcp   |  22  |
|  0.0.0.0/0         |  True   |  -1   |  -1    |  -1  |
+--------------------+---------+-------+--------+------+
```

| 규칙 | 이유 |
|---|---|
| 80 ← 0.0.0.0/0 | 웹 서비스는 누구나 접속해야 하므로 전체 허용 |
| 22 ← 내 IP/32 | SSH는 서버 셸을 여는 관리 포트. 전 세계에 열면 무차별 대입 공격 대상이 된다 |
| 아웃바운드 All | 기본값. `apt`, `curl example.com`처럼 서버가 먼저 나가는 요청에 필요 |
| 전체 포트 허용 없음 | 인바운드는 위 2줄뿐 (`-1` 규칙은 **아웃바운드**에만 있음) |

### 5-4. SSH · 아웃바운드 · nginx

```bash
$ ssh -i ~/.ssh/codyssey-key.pem ubuntu@3.37.156.5
ubuntu@ip-10-0-0-46:~$ ip -4 addr show | grep inet
    inet 127.0.0.1/8 scope host lo
    inet 10.0.0.46/26 metric 100 brd 10.0.0.63 scope global dynamic ens5

# 아웃바운드
ubuntu@ip-10-0-0-46:~$ curl -sI https://example.com | head -1
HTTP/2 200

ubuntu@ip-10-0-0-46:~$ sudo apt-get install -y nginx
ubuntu@ip-10-0-0-46:~$ nginx -v
nginx version: nginx/1.28.3 (Ubuntu)
ubuntu@ip-10-0-0-46:~$ systemctl is-active nginx
active
ubuntu@ip-10-0-0-46:~$ sudo ss -tlnp | grep ':80'
LISTEN 0      511          0.0.0.0:80        0.0.0.0:*    users:(("nginx",pid=1750,fd=5),...)

# 커스텀 설정 적용 후 로컬 검증
ubuntu@ip-10-0-0-46:~$ sudo nginx -t
nginx: configuration file /etc/nginx/nginx.conf test is successful
ubuntu@ip-10-0-0-46:~$ curl -s -o /dev/null -w '%{http_code}\n' http://localhost
200
ubuntu@ip-10-0-0-46:~$ curl -i http://localhost/health
HTTP/1.1 200 OK
...
OK
```

> **관찰:** OS의 네트워크 인터페이스에는 **사설 IP(10.0.0.46)만** 있고 퍼블릭 IP 3.37.156.5는 어디에도 없다.
> 퍼블릭 ↔ 사설 IP 변환은 인스턴스가 아니라 **IGW가 1:1로 수행**한다.
> (적용 직후 `/health`가 한 번 404였다 → [트러블슈팅 케이스 2](docs/troubleshooting.md))

### 5-5. 상태 수집기 설치

```bash
ubuntu@ip-10-0-0-46:~$ sudo systemctl enable --now codyssey-status.timer
ubuntu@ip-10-0-0-46:~$ systemctl list-timers codyssey-status.timer
NEXT                        LEFT LAST                           PASSED UNIT                  ACTIVATES
Sat 2026-12-19 11:49:33 UTC  29s Sat 2026-12-19 11:49:03 UTC 491ms ago codyssey-status.timer codyssey-status.service
```

수집 결과 8개 항목(EC2 · VPC · Subnet · SG · EIP · 아웃바운드 · 웹 서버 · EBS)이 모두 `ok`였다.

---

## 6. 트러블슈팅

상세 보고서: **[docs/troubleshooting.md](docs/troubleshooting.md)**

| # | 증상 | 원인 | 상태 |
|---|---|---|---|
| 1 | `codyssey-iam`으로 연결된 정책 조회 시 `AccessDenied` | 최소권한 정책에 IAM 조회 권한이 없음 (의도된 동작) | 실제 발생 |
| 2 | nginx 설정 적용 직후 `/health` 404 | `systemctl reload`가 비동기라 예전 워커가 요청을 받음 | 실제 발생 |
| 3 | 외부 `/health` timeout (5005ms) | SG 인바운드 80 누락 | 재현 |
| 4 | 외부 `/health` refused (8ms, 비교) | nginx 중지 | 재현 |

---

## 7. 리소스 정리

체크리스트 및 근거: **[docs/cleanup-checklist.md](docs/cleanup-checklist.md)**

```
EIP 분리·반납 → EC2 종료(+EBS 자동삭제) → SG 삭제 → RT 연결해제·삭제 → IGW 분리·삭제 → Subnet 2개 → VPC → 키페어 → Access Key
```

---

## 8. 보너스 과제

- [ ] 보너스 1 – HTTPS 적용 (도메인 + Let's Encrypt) — DuckDNS 도메인 생성 후 [mission_commands.sh](scripts/mission_commands.sh) STEP 6
- [x] 보너스 2 – Docker 컨테이너로 웹 서비스 배포

### 8-2. Docker 컨테이너 배포

| 항목 | 값 |
|---|---|
| 이미지 | `caddy:2-alpine` (공개 이미지) — 설정: [web/Caddyfile](web/Caddyfile) |
| 실행 방식 | `docker run -d --name web --restart unless-stopped` + 콘텐츠·설정 읽기전용 마운트 |
| 포트 매핑 | 호스트 `80` → 컨테이너 `80` (SG가 80만 허용하므로 호스트 포트도 80) |
| 마운트 | `/var/www/html → /srv:ro` (상태 페이지·status.json), `~/Caddyfile → /etc/caddy/Caddyfile:ro`, `caddy_data → /data` (보너스 1 인증서 보관) |
| Caddy를 고른 이유 | 도메인을 적으면 Let's Encrypt 인증서 발급·갱신을 자동으로 해서 보너스 1로 바로 이어진다 |

```bash
# 호스트 nginx가 80을 점유 중 → 먼저 내린다
ubuntu@ip-10-0-0-46:~$ sudo systemctl stop nginx && sudo systemctl disable nginx
ubuntu@ip-10-0-0-46:~$ sudo docker run -d --name web --restart unless-stopped -p 80:80 \
    -v /var/www/html:/srv:ro -v ~/Caddyfile:/etc/caddy/Caddyfile:ro -v caddy_data:/data caddy:2-alpine
ubuntu@ip-10-0-0-46:~$ sudo docker ps
CONTAINER ID   IMAGE            STATUS          PORTS                                                             NAMES
ec4c77e1f782   caddy:2-alpine   Up 14 seconds   443/tcp, 0.0.0.0:80->80/tcp, [::]:80->80/tcp, 2019/tcp, 443/udp   web

# 인스턴스 내부
ubuntu@ip-10-0-0-46:~$ curl -s -o /dev/null -w '%{http_code}\n' http://localhost
200

# [Mac] 외부
$ curl -i http://3.37.156.5/health
HTTP/1.1 200 OK
Content-Type: text/plain; charset=utf-8
Server: Caddy
Content-Length: 2

OK
```

> **관찰:** 응답 헤더의 `Server`가 `nginx/1.28.3`에서 `Caddy`로 바뀌었다. SG 입장에서는 80 뒤에 호스트 프로세스가 있든 컨테이너가 있든 구분하지 않는다. **SG는 인스턴스(ENI) 단위**로 동작하기 때문이다.
> 상태 페이지의 "웹 서버" 칸도 수집기가 자동으로 `docker: caddy:2-alpine · Up …`으로 바꿔 보여 준다.

**검증 스크린샷**

![docker ps — 컨테이너 Up, 0.0.0.0:80->80/tcp](assets/docker-ps.png)
![외부 /health — Server: Caddy](assets/health-external-docker.png)

> 마지막 줄의 `OK%`에서 `%`는 응답 본문이 아니라 zsh 표시다. Caddy의 `respond`는 끝에 줄바꿈 없이 `OK`(2바이트)만 보내서, zsh가 "줄바꿈 없이 끝났다"는 뜻으로 `%`를 붙인다.

---

## 9. 핵심 개념 정리

### 9-1. VPC · Subnet · Route Table · IGW — 트래픽은 어떻게 이어지나

| 구성 요소 | 역할 | 비유 |
|---|---|---|
| **VPC** | AWS 안에 나만 쓰는 격리된 사설 네트워크(10.0.0.0/24) | 아파트 단지 |
| **Subnet** | VPC 주소를 AZ 하나에 묶어 잘라낸 구역(10.0.0.0/26) | 동(棟) |
| **Route Table** | "이 목적지는 어디로 보내라"는 규칙표. 서브넷에 연결해 쓴다 | 단지 안 이정표 |
| **Internet Gateway** | VPC와 인터넷을 잇는 출입구. 사설 IP ↔ 퍼블릭 IP 1:1 변환 | 단지 정문 |

**들어오는 요청:**
```
사용자 → 인터넷 → [IGW] 3.37.156.5 → 10.0.0.46 변환 → [VPC local 라우팅] → [Public Subnet] → [SG 80 검사] → EC2 nginx
```
**나가는 응답 / 서버가 먼저 보내는 요청:**
```
EC2 → [SG: stateful이라 응답은 자동 허용] → [RT 0.0.0.0/0 → IGW] → [IGW] 10.0.0.46 → 3.37.156.5 → 인터넷
```

- 서브넷이 "퍼블릭"인지는 이름이 아니라 **연결된 Route Table에 IGW 경로가 있는가**로 결정된다.
- `10.0.0.0/24`와 `0.0.0.0/0`이 둘 다 맞으면 **더 구체적인(긴 prefix) 경로**가 이긴다. 그래서 VPC 내부 통신은 IGW로 새지 않는다.

### 9-2. Security Group vs IAM

| 구분 | Security Group | IAM |
|---|---|---|
| 막는 대상 | **패킷** (어떤 IP·포트로 들어오나) | **API 호출** (누가 어떤 작업을 하나) |
| 동작 위치 | 인스턴스의 네트워크 인터페이스(ENI) | AWS 계정의 제어 영역(콘솔/CLI/SDK) |
| 예시 | "22번은 내 IP에서만" | "codyssey-iam은 서울 리전 EC2만 생성 가능" |
| 기본값 | 인바운드 전부 거부, 아웃바운드 전부 허용 | 명시적 허용이 없으면 전부 거부 |

> **SG는 데이터 경로(서비스로 들어오는 트래픽)를, IAM은 제어 경로(리소스를 만들고 지우는 권한)를 지킨다.**
> SG를 아무리 잘 짜도 IAM이 Admin이면 누군가 SG를 0.0.0.0/0으로 바꿀 수 있다.

**최소권한 원칙을 왜/어떻게 적용했나**
- **왜:** 키가 유출됐을 때 피해 범위를 권한 범위로 제한하기 위해서다. Admin 키 유출은 계정 전체 유출이지만, 이 정책의 키 유출은 서울 리전 EC2/VPC 조작까지로 한정된다.
- **어떻게:** ① 필요한 액션만 나열 → ② 리전 조건으로 범위 축소 → ③ 거부돼야 할 호출(S3, 타 리전)을 직접 실행해 거부 확인 → ④ 막혀서 진행이 안 되면 `decode-authorization-message`로 막힌 액션 하나만 추가.

### 9-3. 외부 요청이 EC2 웹 서버까지 도달하는 조건

하나라도 빠지면 외부 접속은 실패한다.

| # | 조건 | 이번 설정 | 빠졌을 때 증상 |
|---|---|---|---|
| 1 | VPC에 IGW attach | `codyssey-ig` attached | timeout |
| 2 | 서브넷 RT에 `0.0.0.0/0 → IGW` | `codyssey-rt-public` | timeout (SSH도 실패) |
| 3 | 인스턴스에 퍼블릭 IP | Elastic IP 3.37.156.5 | 접속할 주소가 없음 |
| 4 | SG 인바운드 80 허용 | 80 ← 0.0.0.0/0 | timeout (SSH는 성공) |
| 5 | NACL 허용 | 기본 NACL(전체 허용) 유지 | timeout |
| 6 | 서버 프로세스가 80 LISTEN | nginx → 현재 Caddy 컨테이너 | **refused** |

> 1~5는 "도로", 6은 "집에 사람이 있는가"다. timeout과 refused를 구분하면 어느 쪽 문제인지 바로 좁힐 수 있다.

### 9-4. 과금 요인과 정리 순서

- **대표 과금 요인:** 켜진 EC2 시간, EBS 볼륨(인스턴스가 없어도 남으면 과금), 퍼블릭 IPv4/Elastic IP, t3 unlimited 크레딧, NAT Gateway·ALB·RDS(존재만 해도 시간당 과금), 다른 리전에 잘못 만든 리소스
- **정리 순서와 이유:** 리소스는 **참조되는 동안 지워지지 않는다.** SG는 ENI가 쓰고 있으면, IGW는 VPC에 붙어 있으면, VPC는 안에 서브넷이 있으면 삭제가 거부된다(`DependencyViolation`). 그래서 사용하는 쪽(EC2)부터 담는 쪽(VPC) 순으로 지운다.
