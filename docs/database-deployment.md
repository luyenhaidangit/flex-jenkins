# Nâng cấp flex_core bằng Jenkins

`database/flex-database-ci` dùng SCM polling khoảng mỗi 5 phút và chỉ tự tạo build khi Jenkins phát hiện thay đổi trên `main` của các repo đã checkout (`flex-jenkins`, `flex-k8s`, `flex-database`). Vẫn có thể chạy build thủ công. CI kiểm thử PostgreSQL theo image trong manifest `flex-k8s` và lưu gói changelog cùng SQL xác minh kèm SHA-256. `database/flex-database-deploy` lấy gói từ số build CI đã chỉ định, đối chiếu digest và kiểm tra từng byte so với commit trên nhánh được bảo vệ trước khi chạy. Cấu hình giữ các build CI được chọn để promote cho đến khi mọi môi trường đã dùng xong bundle.

## Thiết lập

1. Cấp phát riêng `flex_core` theo hướng dẫn trong `flex-k8s`. Kiểm tra kết nối bằng role `flex_core_migrator`.
2. Dùng image Jenkins đã đóng gói Liquibase, JDBC, Node.js và psql. Seed job đọc Job DSL và Jenkinsfile từ `main` của `flex-jenkins`.
3. Đặt `FLEX_DB_DEV_HOST` và `FLEX_DB_DEV_PORT` trong cấu hình Compose của Jenkins. Với Jenkins và PostgreSQL trên cùng VPS có thể dùng `host.docker.internal` và NodePort riêng giới hạn bằng firewall. Job DEV dùng khóa `flex_core_db_password` qua reader OpenBao hiện có.
4. Thiết lập host và port tương ứng cho TEST, STAGING hoặc PROD khi đã có đích. Tạo Jenkins credential dạng Username with password với ID `flex-db-test-migrator`, `flex-db-staging-migrator` hoặc `flex-db-prod-migrator`. Các đích này dùng TLS xác thực hostname. Đặt chứng chỉ CA PostgreSQL vào `$JENKINS_HOME/.postgresql/root.crt` để JDBC và psql cùng xác thực kết nối.
5. Chạy job CI, rồi chạy Deploy với `PREVIEW`. Xem artifact xem trước và xác nhận đích. Chạy `UPDATE` trên DEV khi sẵn sàng. Sau lần nghiệm thu đầu tiên, đặt `FLEX_DB_AUTO_DEV=true` để các bản build mới tự xếp lịch cập nhật DEV.
6. Job `database/flex-database-pr` nhận số PR và cần agent Linux riêng có label `database-pr`, Node.js, Liquibase/JDBC, bộ PostgreSQL cùng phiên bản ở `POSTGRES_BIN` và một user không phải root. Cô lập agent khỏi Docker socket, OpenBao, controller và mạng database dùng chung. Có thể gọi job này từ tích hợp sự kiện PR của tổ chức.

## Bằng chứng và xử lý lần chạy lỗi

- Artifact của Deploy chứa báo cáo JSON, SQL xem trước và định danh changeset trước/sau. Artifact preview xuất hiện trước bước phê duyệt.
- `$JENKINS_HOME/flex-database/<môi-trường>-flex_core/last-success.json` lưu mốc thành công độc lập với lịch sử build. Báo cáo chứa đích, commit, digest, build CI, build deploy và dấu vân tay lịch sử. Các job phụ thuộc có thể kiểm tra mốc này trước deploy ứng dụng.
- `pending.json` đánh dấu lần thay đổi đang chạy hoặc cần đối soát. Sau lỗi, chọn đúng build CI và xem preview. Nếu xác minh được chưa có changeset nào chạy, dùng `RECONCILE` để mở lại luồng cập nhật. Nếu schema đã áp dụng đầy đủ, `RECONCILE` xác minh và ghi mốc. Nếu đã áp dụng một phần, điều tra tác dụng của changeset lỗi trước khi phê duyệt `RESUME` đúng build.
- Môi trường có schema cũ mà thiếu lịch sử Liquibase cần đối soát và xác định baseline riêng.
