# AGENTS.md

## Project

`flex-jenkins` là repo quản lý cấu hình Jenkins, Job DSL và Jenkinsfile dùng chung cho hệ thống Flex, được tách dần từ `flex-environment`.
Trong giai đoạn chuyển tiếp, phần gắn với Docker Compose (`mounts/jenkins/`) và script thao tác host (`jenkins/host-*.sh`) vẫn thuộc `flex-environment` cho tới khi được chuyển giao.

## Commands

```bash
bash tests/host-bootstrap.test.sh
bash -n shared/host-ops/host-ssh.sh shared/host-ops/host-bootstrap.sh pipelines/infra/k8s-secret-sync.sh pipelines/infra/install-tools/install-liquibase.sh scripts/03-init-swap.sh
```

## Boundaries — NEVER

- NEVER sửa hoặc xóa job, cấu hình hay `host-*.sh` bên `flex-environment` khi chưa có yêu cầu bàn giao cụ thể.
- NEVER đưa token, mật khẩu, SSH key hoặc secret vào repo; chỉ tham chiếu credential ID trong Jenkins.

## Ask, don't assume

Dừng lại và hỏi trước khi thực hiện nếu task chạm tới một trong các điểm sau:
- Chuyển `seed.groovy` hoặc cấu hình JCasC sang đọc job từ `flex-jenkins`.
- Đổi tên job, thư mục job trên Jenkins hoặc tham số pipeline làm ảnh hưởng trigger, webhook hay `hostOps`.
- Tách một job đang phụ thuộc trực tiếp vào `flex-environment/jenkins/shared/` hoặc script trên host Ubuntu.
