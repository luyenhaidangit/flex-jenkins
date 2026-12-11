# AGENTS.md

## Project

`flex-jenkins` là repo quản lý cấu hình Jenkins, Job DSL và Jenkinsfile dùng chung cho hệ thống Flex, được tách dần từ `flex-environment`.
- Seed Job trên Jenkins (`flex-environment/mounts/jenkins/var/jenkins_home/seeds/seed.groovy`) tải Job DSL (`job-dsl/*.groovy`) và Jenkinsfile (`pipelines/**`) từ `flex-jenkins` (nhánh `main`).
- Chia folder Job DSL dùng chung: `common` (`job-dsl/common.groovy`: `install-tools`, `openbao-sync`, `k8s-secret-sync`, `workstation-sync`) và `infra` (`job-dsl/infra.groovy`: `compose-deploy`, `chuyennguoidilam-deploy`, `nginx-deploy`, `host-ops-sync`, `host-bootstrap`).
- Trong giai đoạn chuyển tiếp, phần gắn với Docker Compose (`mounts/jenkins/`) và script thao tác host (`jenkins/host-*.sh`, `jenkins/nginx-deploy-host.sh`, `setup/05-init-host-ops.sh`) vẫn thuộc `flex-environment`.
- `infra/nginx-deploy`: lấy từ `flex-jenkins/pipelines/infra/nginx-deploy.Jenkinsfile`, giữ nguyên tham số `MODE` (`static|reload|recreate`), gọi `runOnHost("nginx-apply ${params.MODE}")` để chạy `jenkins/nginx-deploy-host.sh` trên host (`flex-environment`).

## Commands

```bash
bash tests/host-runner.test.sh
bash -n shared/host-runner/host-ssh.sh shared/host-runner/run-on-host.sh pipelines/infra/k8s-secret-sync.sh pipelines/infra/install-tools/install-liquibase.sh scripts/03-init-swap.sh
```

## Boundaries — NEVER

- NEVER sửa hoặc xóa job, cấu hình hay `host-*.sh` bên `flex-environment` khi chưa có yêu cầu bàn giao cụ thể.
- NEVER đưa token, mật khẩu, SSH key hoặc secret vào repo; chỉ tham chiếu credential ID trong Jenkins.

## Ask, don't assume

Dừng lại và hỏi trước khi thực hiện nếu task chạm tới một trong các điểm sau:
- Chuyển `seed.groovy` hoặc cấu hình JCasC sang đọc job từ `flex-jenkins`.
- Đổi tên job, thư mục job trên Jenkins hoặc tham số pipeline làm ảnh hưởng trigger, webhook hay `runOnHost` (`hostRunner`).
- Tách một job đang phụ thuộc trực tiếp vào `flex-environment/jenkins/shared/` hoặc script trên host Ubuntu.
