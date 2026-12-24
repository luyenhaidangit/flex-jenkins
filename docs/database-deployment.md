# Nâng cấp flex_core bằng Jenkins

Workflow `.github/workflows/database-ci.yml` trong từng repo `flex-database`, `flex-k8s` và `flex-jenkins` yêu cầu Jenkins chạy `database/flex-database-ci` qua endpoint `/buildWithParameters` khi có push vào `main` (có `paths:` filter), truyền kèm `TRIGGER_REPO` và `TRIGGER_COMMIT`. Repo kích hoạt được checkout đúng SHA đã gửi; hai repo còn lại lấy `main`. Vẫn có thể chạy build thủ công (để trống cả hai tham số = lấy `HEAD` của `main`). CI kiểm thử PostgreSQL theo image trong manifest `flex-k8s` và ghi `release/release.json` gồm `databaseCommit` (cùng `commit`), `pipelineCommit`, `platformCommit`, `postgresImageDigest`, `triggerRepo`, `triggerCommit` và digest image migration bất biến. `database/flex-database-deploy` lấy gói từ số build CI đã chỉ định, đối chiếu digest và kiểm tra từng byte so với commit trên nhánh được bảo vệ trước khi chạy. Cấu hình giữ các build CI được chọn để promote cho đến khi mọi môi trường đã dùng xong bundle.

Sau khi Seed Job đồng bộ, xác nhận job đồng bộ webhook cũ đã bị vô hiệu hóa. Build đầu tiên nạp Jenkinsfile mới và bỏ trigger cũ. Xem kết quả CI trên Jenkins.

## Cấu hình GitHub Actions Secrets

Workflow `.github/workflows/database-ci.yml` cần hai **Repository secrets** trên từng repo `flex-database`, `flex-k8s` và `flex-jenkins` trước khi đưa workflow lên `main`:

1. **Tạo API Token trên Jenkins** (`https://jenkins.luyenhaidangit.pro`):
   - Dùng tài khoản Jenkins có quyền đọc và chạy (`Build`) job `database/flex-database-ci`.
   - Mở tên tài khoản ở góc phải trên → **Security** (hoặc **Configure**) → **API Token** → **Add new Token** → **Generate** và sao chép token.
2. **Khai báo Repository secrets trên GitHub** cho cả ba repo (`luyenhaidangit/flex-database`, `luyenhaidangit/flex-k8s`, `luyenhaidangit/flex-jenkins`):
   - Vào **Settings** → **Secrets and variables** → **Actions** → tab **Secrets** → mục **Repository secrets** → **New repository secret**:
     - `JENKINS_USER`: username đăng nhập Jenkins của tài khoản trên.
     - `JENKINS_API_TOKEN`: API token vừa tạo.
3. **Lưu ý tránh lỗi thường gặp**:
   - Không đặt vào **Repository variables** hoặc **Environment secrets** (workflow không khai báo `environment:`, chỉ đọc **Repository secrets**).
   - Tài khoản GitHub cá nhân không hỗ trợ **Organization secrets** dùng chung giữa nhiều repo, nên cần khai báo trên từng repo (chỉ cấp cho các repo thực sự gọi Jenkins). Khi cần áp dụng cho nhiều repo hoặc xoay token, xem mục **Đồng bộ hoặc xoay secret hàng loạt bằng GitHub CLI (`gh`)** bên dưới.
   - Không lưu giá trị username/token thật trong repository hoặc tài liệu.
4. **Xác minh**:
   - Push một commit hợp lệ lên `main` ở từng repo (hoặc bấm **Re-run all jobs** trên tab **Actions** với lần chạy lỗi trước đó).
   - Workflow thành công khi bước `Trigger flex-database-ci on Jenkins` nhận HTTP `201` và Jenkins xếp lịch `database/flex-database-ci`.

### Đồng bộ hoặc xoay secret hàng loạt bằng GitHub CLI (`gh`)

Do tài khoản GitHub cá nhân không hỗ trợ **Organization secrets**, có thể dùng GitHub CLI (`gh`) để cài đặt hoặc xoay `JENKINS_USER` và `JENKINS_API_TOKEN` cho nhiều repo cùng lúc thay vì nhập tay từng repo.

**Điều kiện:** Đã cài `gh` và chạy `gh auth login` bằng tài khoản có quyền quản trị (Admin) trên các repo đích.

**PowerShell (Windows)** — nhập qua prompt để không lưu token vào lịch sử lệnh:

```powershell
$repos = @('luyenhaidangit/flex-database', 'luyenhaidangit/flex-k8s', 'luyenhaidangit/flex-jenkins')
$jenkinsUser = Read-Host 'JENKINS_USER'
$secureToken = Read-Host 'JENKINS_API_TOKEN' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureToken)
try {
    $jenkinsToken = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    foreach ($r in $repos) {
        $jenkinsUser | gh secret set JENKINS_USER --repo $r
        $jenkinsToken | gh secret set JENKINS_API_TOKEN --repo $r
    }
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    Remove-Variable jenkinsUser, jenkinsToken, secureToken, bstr -ErrorAction SilentlyContinue
}
```

**Bash (Linux/macOS):**

```bash
repos=(
  'luyenhaidangit/flex-database'
  'luyenhaidangit/flex-k8s'
  'luyenhaidangit/flex-jenkins'
)
read -r -p 'JENKINS_USER: ' jenkins_user
read -r -s -p 'JENKINS_API_TOKEN: ' jenkins_token
echo
for r in "${repos[@]}"; do
  printf '%s' "$jenkins_user" | gh secret set JENKINS_USER --repo "$r"
  printf '%s' "$jenkins_token" | gh secret set JENKINS_API_TOKEN --repo "$r"
done
unset jenkins_user jenkins_token
```

**Kiểm tra lại danh sách secret và thời điểm cập nhật:**

```bash
gh secret list --repo luyenhaidangit/flex-database
gh secret list --repo luyenhaidangit/flex-k8s
gh secret list --repo luyenhaidangit/flex-jenkins
```

> Lưu ý nguyên tắc tối thiểu quyền: chỉ thêm repo vào mảng `$repos` / `repos` nếu repo đó thực sự có workflow gọi Jenkins.

## Thiết lập

1. Cấp phát riêng `flex_core` theo hướng dẫn trong `flex-k8s`. Kiểm tra kết nối bằng role `flex_core_migrator`.
2. Dùng image Jenkins đã đóng gói Liquibase, JDBC, Node.js và psql. Seed job đọc Job DSL và Jenkinsfile từ `main` của `flex-jenkins`.
3. Đặt `FLEX_DB_HOST`, `FLEX_DB_PORT` và `FLEX_DB_STATE_REPO` (mặc định `git@github.com:luyenhaidangit/flex-database-state.git`) trong cấu hình Compose của Jenkins. Tạo Private repo state trên GitHub kèm Deploy Key riêng (`Allow write access`), nạp private key vào OpenBao (`flex/jenkins` → `db_state_ssh_private_key`) để JCasC tạo credential `db-state-git-ssh`. Với Jenkins và PostgreSQL trên cùng VPS có thể dùng `host.docker.internal` và NodePort riêng giới hạn bằng firewall; các đích khác dùng TLS xác thực hostname và cần đặt chứng chỉ CA PostgreSQL tại `$JENKINS_HOME/.postgresql/root.crt`. Job dùng khóa `flex_core_db_password` qua reader OpenBao hiện có.
4. Chạy job CI, rồi chạy Deploy với `PREVIEW`. Xem artifact xem trước và xác nhận đích. Chạy `UPDATE` thủ công khi sẵn sàng (CI không tự động gọi CD).
5. Job `database/flex-database-pr` nhận số PR và cần agent Linux riêng có label `database-pr`, Node.js, Liquibase/JDBC, bộ PostgreSQL cùng phiên bản ở `POSTGRES_BIN` và một user không phải root. Cô lập agent khỏi Docker socket, OpenBao, controller và mạng database dùng chung. Có thể gọi job này từ tích hợp sự kiện PR của tổ chức.

## Bằng chứng, Private Git State và xử lý lần chạy lỗi

- Artifact của Deploy chứa báo cáo JSON, SQL xem trước và định danh changeset trước/sau. Artifact preview xuất hiện trước bước phê duyệt.
- Trạng thái bền vững được lưu tại Private Git State (`FLEX_DB_STATE_REPO`, mặc định `git@github.com:luyenhaidangit/flex-database-state.git`, nhánh `FLEX_DB_STATE_BRANCH=main`) thay vì đĩa cục bộ `$JENKINS_HOME` (chỉ giữ `deploy.lock` cục bộ cho `flock`):
  - `ci/last-ci.json`: cache artifactHash và commit của lần CI gần nhất.
  - `databases/flex_core/<env>/last-success.json` (`dev`, `uat`, `prod`): mốc thành công riêng theo từng môi trường, chứa môi trường, đích, commit, digest, build CI, build deploy và dấu vân tay lịch sử (`historyAfter`).
  - `databases/flex_core/<env>/pending.json`: cờ đánh dấu lần thay đổi đang chạy hoặc cần đối soát; được **commit + push trước** khi chạy `liquibase update` (fail-fast nếu push lỗi).
- CI (`database/flex-database-ci`) thu thập toàn bộ baseline từ `databases/flex_core/*/last-success.json` trong Private Git State (kèm danh sách ref bổ sung qua `DB_BASELINE_REFS`), loại trùng SHA, rồi chạy kiểm tra cấu trúc (`--baseline-ref`) và kiểm thử nâng cấp PostgreSQL cho **từng** baseline. Nếu chưa có baseline nào, CI vẫn kiểm thử nâng cấp mặc định thay vì phụ thuộc cứng vào CD.
- Nếu `liquibase update` + `verification.sql` đã thành công trên DB nhưng bước `git push` cập nhật `last-success.json` thất bại do sự cố mạng/GitHub, job sẽ báo lỗi rõ ràng và giữ `pending.json` trên remote. Khi GitHub khôi phục, chạy lại `MODE=RECONCILE` với cùng `CI_BUILD` để xác minh và ghi nhận `last-success.json`.
- Sau lỗi migration thông thường, chọn đúng môi trường, đúng build CI và xem preview. Nếu xác minh được chưa có changeset nào chạy, dùng `RECONCILE` để xóa `pending.json` và mở lại luồng cập nhật. Nếu schema đã áp dụng đầy đủ, `RECONCILE` xác minh và ghi mốc. Nếu đã áp dụng một phần, điều tra tác dụng của changeset lỗi trước khi phê duyệt `RESUME` đúng build.
- Môi trường có schema cũ mà thiếu lịch sử Liquibase cần đối soát và xác định baseline riêng.
