# flex-jenkins

Xem [vận hành nâng cấp flex_core](docs/database-deployment.md) để cấu hình folder Jenkins `database`, kết nối PostgreSQL và đối soát lịch sử triển khai.

Repo quản lý cấu hình Jenkins, Job DSL và các CI/CD pipeline dùng chung cho hệ thống Flex (tách dần từ `flex-environment`).

## Phạm vi trong giai đoạn chuyển tiếp

- **Thuộc `flex-jenkins`**: các Job DSL, Jenkinsfile và shared library mới hoặc đã được tách khỏi `flex-environment`.
- **Vẫn ở `flex-environment`**: Docker Compose mount (`mounts/jenkins/`), `jenkins.yaml`, `seed.groovy` và nhóm script thao tác host (`jenkins/host-*.sh`) cho đến khi hoàn tất bàn giao.

## Quy ước

- Không lưu token, mật khẩu hay secret trong repo; luôn tham chiếu qua Jenkins credential ID.
- Các file `.sh`, `.groovy`, `.Jenkinsfile`, `.yaml` dùng line ending `LF`.
