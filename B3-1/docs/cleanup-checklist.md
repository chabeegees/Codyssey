# 리소스 정리 체크리스트

- 리전: `ap-northeast-2` (서울)
- 추적 방법: 모든 리소스 이름이 `codyssey-`로 시작 → `Name=tag:Name,Values=codyssey-*` 필터로 잔존 여부 확인
- 정리 일시: `YYYY-MM-DD HH:MM KST`  <!-- 정리 후 작성 -->
- 정리 명령: [scripts/mission_commands.sh](../scripts/mission_commands.sh) 5단계

## 정리 대상 (생성 시점부터 추적)

| 리소스 | ID | 과금 여부 |
|---|---|---|
| EC2 `codyssey-ec2` | `i-059519a1dd31561f5` | 실행 시간 |
| EBS 루트 볼륨 | `vol-0dedd3fd4b114b43e` | GB-월 (DeleteOnTermination=true) |
| Elastic IP `codyssey-ip` | `eipalloc-0347dc7a9d1127ca1` (3.37.156.5) | **연결 여부와 무관하게 시간당** |
| Security Group `codyssey-sg` | `sg-0b94646a9ea1ef8f0` | 없음 |
| Security Group `launch-wizard-1` | `sg-0c352419d88d98edb` | 없음 (미사용, 22 ← 0.0.0.0/0 규칙 → 남겨두지 않음) |
| Route Table `codyssey-rt-public` | `rtb-0db1a163ef545d46e` | 없음 |
| Route Table `codyssey-rt-default` (Main) | `rtb-03318c9c25ecbcebc` | 없음 (VPC 삭제 시 자동 삭제) |
| Internet Gateway `codyssey-ig` | `igw-011d62c89081601b3` | 없음 |
| Subnet `codyssey-public-subnet` | `subnet-0084c26df7a4750f8` | 없음 |
| Subnet `codyssey-private-subnet` | `subnet-09d9fcb8a23c2b884` | 없음 |
| VPC `codyssey-vpc` | `vpc-06b22e99721dd8a07` | 없음 |
| 키페어 `codyssey-key` | — | 없음 |
| IAM Access Key (`codyssey-iam`) | — | 없음 (유출 위험) |

## 왜 이 순서인가

리소스는 **붙어 있으면 지워지지 않는다** (`DependencyViolation`). 사용하는 쪽부터 떼고, 담는 쪽(VPC)을 마지막에 지운다.

```
EIP 분리·반납 → EC2 종료(+EBS 자동삭제) → SG 2개 삭제 → RT 연결해제·삭제 → IGW 분리·삭제 → Subnet 2개 삭제 → VPC 삭제 → 키페어 삭제 → Access Key 삭제
```

## 체크리스트

| # | 항목 | 확인 명령 / 위치 | 기대값 | 완료 |
|---|---|---|---|---|
| 1 | Elastic IP Release | `aws ec2 describe-addresses --query 'Addresses[].PublicIp'` | `[]` | ☐ |
| 2 | EC2 Terminated | `aws ec2 describe-instances --instance-ids i-059519a1dd31561f5 --query 'Reservations[0].Instances[0].State.Name'` | `"terminated"` | ☐ |
| 3 | EBS 볼륨 삭제 (미사용 포함) | `aws ec2 describe-volumes --query 'Volumes[].VolumeId'` | `[]` | ☐ |
| 4 | Security Group 삭제 | `aws ec2 describe-security-groups --filters Name=vpc-id,Values=vpc-06b22e99721dd8a07` | VPC 없음 오류 또는 `[]` | ☐ |
| 5 | Route Table 삭제 | `aws ec2 describe-route-tables --filters Name=tag:Name,Values='codyssey-*'` | `[]` | ☐ |
| 6 | Internet Gateway Detach·삭제 | `aws ec2 describe-internet-gateways --filters Name=tag:Name,Values='codyssey-*'` | `[]` | ☐ |
| 7 | Subnet 삭제 | `aws ec2 describe-subnets --filters Name=tag:Name,Values='codyssey-*'` | `[]` | ☐ |
| 8 | VPC 삭제 | `aws ec2 describe-vpcs --filters Name=tag:Name,Values='codyssey-*'` | `[]` | ☐ |
| 9 | 키페어 삭제 | `aws ec2 describe-key-pairs --key-names codyssey-key` | `InvalidKeyPair.NotFound` | ☐ |
| 10 | NAT Gateway | `aws ec2 describe-nat-gateways --filter Name=state,Values=available,pending` | `[]` (미생성) | ☐ |
| 11 | ELB/ALB | 콘솔 EC2 > Load Balancers | 없음 (미생성) | ☐ |
| 12 | RDS | 콘솔 RDS > Databases | 없음 (미생성) | ☐ |
| 13 | IAM Access Key 비활성화·삭제 | 콘솔 IAM > Users > codyssey-iam > Security credentials | Access key 없음 | ☐ |
| 14 | (권장) Billing 확인 | 콘솔 Billing and Cost Management > Bills / Free Tier | 과금 항목 없음 | ☐ |

## 정리 근거 (실행 로그)

```bash
# (정리 후 위 확인 명령의 실제 출력 붙이기)
```

스크린샷(선택): `assets/billing.png`, `assets/ec2-terminated.png`

## 과금이 생기는 대표 요인 (이번 실습 기준)

| 요인 | 왜 과금되나 | 대응 |
|---|---|---|
| EC2 실행 시간 | 켜져 있는 동안 시간당 (프리티어 한도 초과분) | 실습 후 terminate |
| t3 **unlimited** 크레딧 | CPU 버스트 초과분이 추가 과금 (t3 기본값) | `codyssey-ec2`를 `standard`로 변경 |
| EBS 볼륨 | 인스턴스가 지워져도 **볼륨이 남으면** GB-월 과금 | `DeleteOnTermination=true` + 볼륨 목록 조회 |
| 퍼블릭 IPv4 / Elastic IP | 퍼블릭 IPv4는 사용 시간당, EIP는 미연결이어도 과금 | EIP Release 필수 |
| NAT Gateway / ALB / RDS | 존재만 해도 시간당 | 생성하지 않음 |
| 다른 리전 리소스 | 콘솔 리전을 잘못 고르면 "안 보이는데 과금" | IAM 정책에 서울 리전 조건 |
