# AGENTS.md

## Project

`flex-jenkins` là repo quản lý cấu hình Jenkins, Job DSL và Jenkinsfile dùng chung cho hệ thống Flex, được tách dần từ `flex-environment`.
- Seed Job trên Jenkins (`flex-environment/mounts/jenkins/var/jenkins_home/seeds/seed.groovy`) tải Job DSL (`job-dsl/*.groovy`) và Jenkinsfile (`pipelines/**`) từ `flex-jenkins` (nhánh `main`).
- GitHub Actions `.github/workflows/jenkins-seed.yml` tự động kích hoạt `seed` trên Jenkins khi push vào `main` có thay đổi ở `job-dsl/**/*.groovy` hoặc `.github/workflows/jenkins-seed.yml` — không nhắc người dùng chạy tay Seed Job sau khi push các file này (chỉ nhắc kiểm tra kết quả workflow nếu cần).
- Chia folder Job DSL dùng chung: `common` (`job-dsl/common.groovy`: `install-tools`, `openbao-sync`, `k8s-secret-sync`, `workstation-sync`) và `infra` (`job-dsl/infra.groovy`: `compose-deploy`, `nginx-deploy`, `jenkins-host-access`, `host-bootstrap`).
- Trong giai đoạn chuyển tiếp, phần gắn với Docker Compose (`mounts/jenkins/`) và script thao tác host (`jenkins/host-*.sh`, `jenkins/nginx-deploy-host.sh`, `setup/init-host-ops.sh`) vẫn thuộc `flex-environment`.

## Commands

```bash
bash tests/host-runner.test.sh
bash tests/openbao-sync.test.sh   # cần jq
bash -n shared/host-runner/host-ssh.sh shared/host-runner/run-on-host.sh shared/host-runner/actions/*.sh pipelines/common/k8s-secret-sync/k8s-secret-sync.sh pipelines/common/openbao-sync/openbao-sync.sh pipelines/common/install-tools/liquibase/install-liquibase.sh scripts/init-swap.sh
```

- Khi thêm hoặc sửa action/validation trong `shared/host-runner/`, phải bổ sung hoặc cập nhật test case tương ứng trong `tests/host-runner.test.sh`.
- Giữ `shared/host-runner/run-on-host.sh` làm entry point mỏng (validate, helper dùng chung, dispatch); đặt logic theo nhóm hành động trong `shared/host-runner/actions/*.sh` (không dồn nhiều nhóm vào 1 file, không tách vụn mỗi action 1 file) và tái sử dụng `run_sudo_launcher` thay cho lặp mẫu `sudo -n`/bắt mã `255`.

## Jenkins stages

- Tách stage trong `Jenkinsfile` khi người vận hành cần theo dõi riêng tiến độ, đích ghi hoặc cách xử lý lỗi của một bước. Đặt tên stage theo việc người vận hành cần nhận diện. Gom các lệnh phục vụ cùng một kết quả trong một stage. Dùng `Jenkinsfile` để điều phối và cho phép nhiều stage gọi các lệnh con của cùng một script hoặc CLI.
- Nêu rõ tại điểm gọi script: kết quả nào dừng pipeline, kết quả nào đánh dấu stage lỗi nhưng vẫn cho phép chạy bước sau, và khi nào toàn build thất bại. Khi đổi giao ước này, kiểm thử kết quả trả về của script và đối chiếu trạng thái stage cùng kết quả build ở lớp pipeline.
- Mẫu: [`openbao-sync`](pipelines/common/openbao-sync/Jenkinsfile) dừng trước khi ghi nếu kiểm tra đầu vào lỗi. Lỗi từng mục đánh dấu stage và build thất bại nhưng vẫn cho phép chạy bước gia hạn. [`tests/openbao-sync.test.sh`](tests/openbao-sync.test.sh) kiểm tra kết quả trả về của từng lệnh con.

## Jenkins triggers

- Job CI chạy theo thay đổi Git dùng `pollSCM` hoặc webhook. Dùng `cron` cho job có nhiệm vụ chạy theo giờ kể cả khi đầu vào không đổi. Thoát sớm sau checkout vẫn tạo build.
- Mỗi trigger có một nơi khai báo trong Job DSL hoặc Jenkinsfile. Trước khi chuyển nơi khai báo, kiểm tra trigger trên Jenkins và xác nhận lịch vẫn tồn tại sau khi Seed Job chạy.
- Ngoại lệ `common/openbao-sync`: giữ cùng biểu thức `cron` và múi giờ trong [`job-dsl/common.groovy`](job-dsl/common.groovy) và [`Jenkinsfile`](pipelines/common/openbao-sync/Jenkinsfile). Khi đổi lịch, cập nhật đồng thời hai nơi. Khi kiểm thử phương án hợp nhất, đối chiếu lịch hiện tại rồi xác minh lịch với cấu hình đề xuất sau cả Seed Job và một lượt build.
- Khi sửa trigger CI, xác nhận loại trigger và các repo được theo dõi trên Jenkins. Kiểm tra ít nhất một lượt polling khi source không đổi để xác nhận hàng đợi và số build không tăng.
- Với job CI nhận sự kiện từ nhiều repo (qua GitHub Actions), truyền `TRIGGER_REPO` và `TRIGGER_COMMIT` (`buildWithParameters`), checkout đúng SHA kích hoạt nếu có, và ghi đầy đủ commit thực tế của từng repo cùng digest image nền vào metadata phát hành (`release.json`).

## Boundaries — NEVER

- NEVER sửa hoặc xóa job, cấu hình hay `host-*.sh` bên `flex-environment` khi chưa có yêu cầu bàn giao cụ thể.
- NEVER đưa token, mật khẩu, SSH key hoặc secret vào repo; chỉ tham chiếu credential ID trong Jenkins.
- NEVER để job CI tự động gọi/xếp lịch job CD (deploy) lên môi trường ngoài `dev`; uat và prod phải do người vận hành chủ động kích hoạt sau khi kiểm tra kết quả hoặc preview. Ngoại lệ duy nhất: `flex-database-ci` tự triển khai `dev` với bản chưa được xác minh ở `dev`.

## Ask, don't assume

Dừng lại và hỏi trước khi thực hiện nếu task chạm tới một trong các điểm sau:
- Chuyển `seed.groovy` hoặc cấu hình JCasC sang đọc job từ `flex-jenkins`.
- Đổi tên job, thư mục job trên Jenkins hoặc tham số pipeline làm ảnh hưởng trigger, webhook hay `runOnHost` (`hostRunner`).
- Tách một job đang phụ thuộc trực tiếp vào `flex-environment/jenkins/shared/` hoặc script trên host Ubuntu.
