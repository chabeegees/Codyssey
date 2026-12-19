# 트러블슈팅 보고서

> 계정 ID와 내 공인 IP 일부는 마스킹했다.

## 진단 원칙 — 바깥에서 안쪽으로, 한 층씩 지운다

```
내 PC → 인터넷 → IGW → Route Table(0.0.0.0/0) → Subnet → Security Group → EC2 OS → nginx(:80)
```

| 증상 | 의미 | 의심 층 |
|---|---|---|
| `(28) Connection timed out` | 패킷이 **조용히 버려짐** | Security Group / Route Table / IGW / 퍼블릭 IP |
| `(7) Connection refused` | OS까지 **도달했지만** 그 포트를 듣는 프로세스가 없음 | nginx 중지, 포트 불일치 |
| `HTTP 404 / 502` | nginx까지 **도달**, 설정·콘텐츠 문제 | nginx 설정, 파일 경로 |
| `AccessDenied` / `UnauthorizedOperation` | 패킷이 아니라 **API 호출**이 거부됨 | IAM 정책 |

> timeout은 네트워크 층, refused는 서버 층이다. SG는 거부할 때 응답 없이 버리기 때문에 timeout이 난다.

---

## 케이스 1. IAM 사용자로 자기 정책 조회 시 AccessDenied

| 항목 | 내용 |
|---|---|
| **증상** | `codyssey-iam` 프로필로 연결된 정책을 확인하려고 `aws iam list-attached-user-policies`를 실행하자 `AccessDenied` |
| **원인 가설** | ① 액세스 키가 잘못 등록됨 ② 정책에 IAM 조회 액션(`iam:List*`)이 없음 |
| **검증** | ① `sts get-caller-identity`가 `user/codyssey-iam`을 반환 → 키는 정상. ② 에러 문구가 *"no identity-based policy allows the iam:ListAttachedUserPolicies action"* → 정책에 해당 액션이 없다는 뜻. 관리자 계정으로 `codyssey-role` 원문을 조회해 `iam:` 액션이 하나도 없음을 확인 |
| **조치** | 정책에 IAM 권한을 **추가하지 않았다.** IAM 조회는 실습(EC2/VPC/SG 구성)과 무관하므로, 정책 확인은 관리자 계정에서 하기로 했다 |
| **결과** | 관리자 계정에서 `codyssey-role`이 `codyssey-iam`에 연결된 유일한 정책임을 확인. `codyssey-iam`의 EC2 조회(`describe-vpcs`)는 정상 동작 |
| **재발 방지** | 권한 오류가 나면 먼저 "이 작업이 실습에 필요한가"를 판단한다. 필요하면 `aws sts decode-authorization-message`로 막힌 액션을 확인해 **그 액션 하나만** 추가하고, 필요 없으면 다른 계정에서 처리한다 |

### 검증 로그

```bash
# [증상]
$ aws iam list-attached-user-policies --user-name codyssey-iam --profile codyssey
aws: [ERROR]: An error occurred (AccessDenied) when calling the ListAttachedUserPolicies operation:
User: arn:aws:iam::7991****5792:user/codyssey-iam is not authorized to perform: iam:ListAttachedUserPolicies
on resource: user codyssey-iam because no identity-based policy allows the iam:ListAttachedUserPolicies action

# [가설 ① 배제] 키는 정상 — 의도한 사용자로 인증됨
$ aws sts get-caller-identity --profile codyssey
AWS: 7991****5792 arn:aws:iam::7991****5792:user/codyssey-iam

# [가설 ② 확인] 관리자 계정으로 조회: 연결된 정책은 codyssey-role 하나, 원문에 iam: 액션 없음
$ aws iam list-attached-user-policies --user-name codyssey-iam
ATTACHEDPOLICIES  arn:aws:iam::7991****5792:policy/codyssey-role  codyssey-role

# [결과] 실습에 필요한 EC2 조회는 정상
$ aws ec2 describe-vpcs --query 'Vpcs[].VpcId' --profile codyssey
[
    "vpc-06b22e99721dd8a07"
]
```

> **관찰:** IAM 거부는 네트워크 오류와 달리 timeout 없이 즉시 돌아오고, 막힌 **액션 이름**을 에러에 그대로 알려 준다.
> 그래서 "무엇을 추가할지"를 추측하지 않고 정확히 고를 수 있다. 같은 이유로 `aws s3 ls`(S3)와 `--region us-east-1`(타 리전)도 거부되는 것을 확인했다 → [README 5-1](../README.md#5-1-iam-최소권한).

---

## 케이스 2. nginx 설정 적용 직후 `/health`가 404

실제로 겪은 문제다. 커스텀 설정을 적용하고 바로 확인했더니 `/`는 200인데 `/health`만 404였다.

| 항목 | 내용 |
|---|---|
| **증상** | `nginx -t` 통과 → `systemctl reload nginx` → 바로 `curl -i http://localhost/health` 했더니 `404 Not Found`. 같은 시점에 `/`는 200 |
| **원인 가설** | ① 바꾼 파일이 nginx에 연결돼 있지 않음 (`sites-enabled` 링크 누락, 다른 경로를 include) ② 설정은 맞지만 reload가 아직 끝나지 않아 예전 설정의 워커가 요청을 받음 |
| **검증** | ① `sites-enabled/default`가 `sites-available/default`를 가리키는 링크이고, `nginx.conf`가 `sites-enabled/*`를 include하며, `nginx -T`(실제로 로드된 전체 설정)에 `location = /health`가 들어 있음 → 가설 ① 배제. ② **아무것도 바꾸지 않고** 몇 초 뒤 같은 요청을 보내자 200 OK. 새 워커 시작 시각 11:48:31, 404 응답 시각 11:48:32 → reload 직후의 짧은 전환 구간 |
| **조치** | 설정 변경 없음. 재요청으로 200 확인 |
| **결과** | `HTTP/1.1 200 OK` / `OK` |
| **재발 방지** | `systemctl reload`는 신호만 보내고 바로 끝난다(비동기). 적용 확인은 1~2초 뒤에 하고, 실패하면 설정을 고치기 전에 **한 번 더 요청**한다. 명령 모음 STEP 2에 `sleep 2`를 넣었다. 설정이 의심되면 파일이 아니라 `nginx -T`로 **실제 로드된 설정**을 본다 |

```bash
# [증상]
ubuntu@ip-10-0-0-46:~$ sudo nginx -t && sudo systemctl reload nginx
nginx: configuration file /etc/nginx/nginx.conf test is successful
ubuntu@ip-10-0-0-46:~$ curl -s -o /dev/null -w '%{http_code}\n' http://localhost
200
ubuntu@ip-10-0-0-46:~$ curl -i http://localhost/health
HTTP/1.1 404 Not Found
Server: nginx/1.28.3 (Ubuntu)
Date: Sat, 19 Dec 2026 11:48:32 GMT

# [가설 ① 배제] 파일 연결과 실제 로드된 설정 확인
ubuntu@ip-10-0-0-46:~$ ls -la /etc/nginx/sites-enabled/
lrwxrwxrwx 1 root root 34 Dec 19 11:48 default -> /etc/nginx/sites-available/default
ubuntu@ip-10-0-0-46:~$ grep -n include /etc/nginx/nginx.conf
61:	include /etc/nginx/sites-enabled/*;
ubuntu@ip-10-0-0-46:~$ sudo nginx -T 2>/dev/null | grep -n -E '^# configuration file|location'
190:# configuration file /etc/nginx/sites-enabled/default:
204:    location = /health {
211:    location = /status.json {
215:    location / {

# [가설 ② 확인] 아무것도 바꾸지 않고 재요청 → 200
ubuntu@ip-10-0-0-46:~$ curl -i http://localhost/health
HTTP/1.1 200 OK
Date: Sat, 19 Dec 2026 11:48:50 GMT
Content-Type: text/plain
OK
ubuntu@ip-10-0-0-46:~$ ps -o pid,lstart,cmd -C nginx
   1746 Sat Dec 19 11:48:27 2026 nginx: master process ...
   1832 Sat Dec 19 11:48:31 2026 nginx: worker process      ← reload로 새로 뜬 워커
```

> **관찰:** "설정을 고쳤는데 안 바뀐다"는 대부분 설정 파일 문제라고 생각하기 쉽다. 하지만 이번에는 파일이 아니라 **확인한 시점**이 문제였다.
> 그래서 설정을 다시 건드리기 전에 ① 실제 로드된 설정(`nginx -T`) ② 같은 요청 재시도부터 해서 원인을 좁혔다.

---

## 케이스 3. 외부에서 웹 접속 불가 (Connection timed out)

[scripts/mission_commands.sh](../scripts/mission_commands.sh) STEP 4로 SG 80 규칙을 일부러 빼서 재현했다.

| 항목 | 내용 |
|---|---|
| **증상** | `curl -m 5 http://3.37.156.5/health`가 5초 동안 응답 없이 `(28) Connection timed out` |
| **원인 가설** | ① 인스턴스 다운 ② 웹 서버 중지 ③ 라우팅(IGW 경로) 누락 ④ SG 80 인바운드 누락 |
| **검증** | ① `describe-instances` → `running` ③ 같은 경로를 타는 SSH(22)는 접속됨 → IGW·라우팅·퍼블릭 IP 정상 ② 서버 안 `curl localhost/health` → 200 ④ SG 인바운드에 22만 있고 **80이 없음** |
| **조치** | SG에 `tcp/80 ← 0.0.0.0/0` 재추가 |
| **결과** | `HTTP/1.1 200 OK` / `OK` |
| **재발 방지** | 배포 체크리스트에 "SG 인바운드 80·22 확인(`describe-security-group-rules`)" 추가. timeout이면 SG/라우팅부터 본다 |

```bash
$ aws ec2 revoke-security-group-ingress --group-id sg-0b94646a9ea1ef8f0 --protocol tcp --port 80 --cidr 0.0.0.0/0
True

# [증상]
$ curl -m 5 -i http://3.37.156.5/health
curl: (28) Connection timed out after 5005 milliseconds

# [가설 ① 배제]
$ aws ec2 describe-instances --instance-ids i-059519a1dd31561f5 --query 'Reservations[0].Instances[0].State.Name'
running

# [가설 ②③ 배제] SSH는 붙고(= 경로 정상), 서버 안에서는 200(= 웹 서버 정상)
$ ssh -i ~/.ssh/codyssey-key.pem ubuntu@3.37.156.5 'curl -s -o /dev/null -w "%{http_code}\n" http://localhost/health'
200

# [가설 ④ 확인] 인바운드에 80이 없다
$ aws ec2 describe-security-group-rules --filters Name=group-id,Values=sg-0b94646a9ea1ef8f0 \
    --query 'SecurityGroupRules[?!IsEgress].{From:FromPort,Cidr:CidrIpv4}' --output table
+--------------------+--------+
|        Cidr        | From   |
+--------------------+--------+
|  121.135.xx.xx/32  |  22    |
+--------------------+--------+

# [조치]
$ aws ec2 authorize-security-group-ingress --group-id sg-0b94646a9ea1ef8f0 --protocol tcp --port 80 --cidr 0.0.0.0/0
True

# [결과]
$ curl -m 5 -i http://3.37.156.5/health
HTTP/1.1 200 OK
OK
```

> **관찰:** "SSH는 되는데 HTTP만 안 된다"는 사실 하나로 IGW·Route Table·퍼블릭 IP 가설이 한 번에 지워졌다.
> 같은 경로를 타는 두 포트 중 하나만 실패하면, 경로가 아니라 **포트 단위 필터(SG)** 문제다.

---

## 케이스 4 (비교). 웹 서버 중지 시 Connection refused

| 항목 | 내용 |
|---|---|
| **증상** | `curl http://3.37.156.5/health`가 **8ms 만에** `(7) Couldn't connect to server` |
| **원인 가설** | 패킷은 OS까지 왔으나 80을 LISTEN하는 프로세스가 없음 |
| **검증** | `systemctl is-active nginx` → `inactive`, `ss -tlnp \| grep :80` → 출력 없음 |
| **조치** | `sudo systemctl start nginx` (`is-enabled` → `enabled`로 재부팅 시 자동 시작도 확인) |
| **결과** | 200 OK 복구 |
| **재발 방지** | 설정 변경 시 `nginx -t` 후 `reload`. 상태 페이지의 "웹 서버" 불빛으로 30초 안에 감지 |

```bash
$ ssh -i ~/.ssh/codyssey-key.pem ubuntu@3.37.156.5 'sudo systemctl stop nginx'

# [증상]
$ curl -m 5 -i http://3.37.156.5/health
curl: (7) Failed to connect to 3.37.156.5 port 80 after 8 ms: Couldn't connect to server

# [검증]
$ ssh ... 'systemctl is-active nginx; sudo ss -tlnp | grep :80'
inactive
(80 LISTEN 없음)

# [조치]
$ ssh ... 'sudo systemctl start nginx; systemctl is-active nginx; systemctl is-enabled nginx'
active
enabled

# [결과]
$ curl -m 5 -i http://3.37.156.5/health
HTTP/1.1 200 OK
OK
```

> **관찰:** 케이스 3은 **5005ms** 기다린 뒤 timeout, 케이스 4는 **8ms** 만에 refused.
> 빨리 거절당했다는 건 응답(RST)이 돌아왔다는 뜻이고, 그러려면 패킷이 SG와 라우팅을 **통과**했어야 한다. 시간 하나로 문제 층이 갈린다.

---

## (참고) 실습 중 만나기 쉬운 다른 케이스

| 증상 | 원인 | 확인 / 조치 |
|---|---|---|
| 어제 되던 SSH가 timeout | 와이파이가 바뀌어 **내 공인 IP 변경** → SG 22의 `/32` 불일치 | `curl checkip.amazonaws.com`과 SG 22 CIDR 비교 → 규칙 수정 |
| `UNPROTECTED PRIVATE KEY FILE!` | 키 파일 권한이 느슨함 | `chmod 400 ~/.ssh/codyssey-key.pem` |
| `Permission denied (publickey)` | 사용자명 오류 (Ubuntu는 `ubuntu`) | 사용자명 확인 |
| VPC 삭제 시 `DependencyViolation` | IGW가 붙어 있거나 서브넷/ENI 잔존 | 정리 순서(EC2→SG→RT→IGW→Subnet→VPC) 준수 |
