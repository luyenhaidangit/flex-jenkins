# Nâng cấp flex_core bằng Jenkins

Workflow `.github/workflows/database-ci.yml` trong từng repo `flex-database`, `flex-k8s` và `flex-jenkins` yêu cầu Jenkins chạy `database/flex-database-ci` qua endpoint `/buildWithParameters` khi có push vào `main` (có `paths:` filter), truyền kèm `TRIGGER_REPO` và `TRIGGER_COMMIT`. Repo kích hoạt được checkout đúng SHA đã gửi; hai repo còn lại lấy `main`. Vẫn có thể chạy build thủ công (để trống cả hai tham số = lấy `HEAD` của `main`). CI kiểm thử PostgreSQL theo image trong manifest `flex-k8s` và ghi `release/release.json` gồm `databaseCommit` (cùng `commit`), `pipelineCommit`, `platformCommit`, `postgresImageDigest`, `triggerRepo`, `triggerCommit` và digest image migration bất biến. CI cũng ghi `release/schema.sql` là schema chuẩn của gói, rồi phát hành cả hai vào `releases/<phiên bản>/` của repo state. `database/flex-database-deploy` lấy bản theo phiên bản từ repo state, đối chiếu commit, digest và mã băm schema trước khi chạy, nên không phụ thuộc lịch sử build CI.

Pull request của `flex-database` được kiểm tra bằng GitHub Actions trong chính repo đó (`database-pr.yml`), không dùng Jenkins hay secret.

Lần chạy đầu sau khi thêm tham số mới dùng Jenkinsfile để nạp tham số; nếu job CI hoặc Deploy chưa hiện `DB_BASELINE_REFS`, `BACKUP` thì chạy Seed Job trước.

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
3. Khai báo đích của từng môi trường trong Compose của Jenkins (`flex-environment`), mỗi môi trường một database riêng:

   | Môi trường | Biến | Khóa trong secret `postgres` của OpenBao |
   | --- | --- | --- |
   | `dev` | `FLEX_DB_DEV_HOST`, `FLEX_DB_DEV_PORT` | `flex_core_db_password` |
   | `uat` | `FLEX_DB_UAT_HOST`, `FLEX_DB_UAT_PORT` | `flex_core_uat_db_password` |
   | `prod` | `FLEX_DB_PROD_HOST`, `FLEX_DB_PROD_PORT` | `flex_core_prod_db_password` |

   Môi trường thiếu biến hoặc trùng đích với môi trường khác bị từ chối trước khi kết nối. `host.docker.internal` dùng cho PostgreSQL cùng VPS; đích khác bắt buộc TLS xác thực hostname và cần CA tại `$JENKINS_HOME/.postgresql/root.crt`.
4. Tạo repo state riêng tư (`FLEX_DB_STATE_REPO`, mặc định `git@github.com:luyenhaidangit/flex-database-state.git`) kèm Deploy Key có quyền ghi; nạp private key vào OpenBao (`flex/jenkins` → `db_state_ssh_private_key`) để JCasC tạo credential `db-state-git-ssh`.
5. Credential `github-ssh` phải ghi được `flex-database` để đẩy tag phát hành.

## Triển khai

Phiên bản bản phát hành có dạng `<releaseVersion>-<shortSha>` (ví dụ `1.0.0.1-e6e7aa1`); khi cùng tên nhưng khác image, schema hoặc phiên bản PostgreSQL thì thêm `-r2`, `-r3`. Bản đã phát hành không bị ghi đè. Số build CI chỉ để tra log.

1. CI đạt thì tự chạy Deploy `dev` với `MODE=UPDATE` khi bản đó chưa được xác minh ở `dev` và nội dung artifact còn khớp đỉnh `main`. Vì vậy lượt CI hỏng giữa chừng chỉ cần chạy lại; bản đã xác minh ở `dev` không được triển khai lại.
2. Triển khai uat, prod: chọn `ENVIRONMENT`, giữ hoặc đổi `ARTIFACT_VERSION` (mặc định bản mới nhất), để `MODE=UPDATE`. Một lượt chạy xem trước, chờ phê duyệt, rồi áp dụng đúng bản đó. Đọc môi trường, đích, phiên bản và danh sách changeset trong log trước khi duyệt.
3. `PREVIEW` chỉ xem trước. `PINNED_VERSION` thường để trống (CI dùng ô này). Danh sách `ARTIFACT_VERSION` chỉ có 20 bản mới nhất; cần đối soát hoặc đưa lên môi trường sau một bản cũ hơn thì nhập phiên bản đó vào `PINNED_VERSION`, nó được ưu tiên hơn danh sách. Xem phiên bản trong `releases/` của repo state.

Lượt đang chờ phê duyệt làm lượt sau (kể cả dev tự động) phải xếp hàng tối đa 15 phút.

| | `dev` | `uat` | `prod` |
| --- | --- | --- | --- |
| Gói phải xác minh trước ở | — | `dev` | `uat` |
| Phê duyệt `UPDATE` | Không | Có | Có |
| Sao lưu và khôi phục thử | Khi bật `BACKUP` | Luôn | Luôn |

`RECONCILE` và `RESUME` luôn cần phê duyệt. Bước phê duyệt hết hạn sau 15 phút. Jenkins hiện cho mọi tài khoản đăng nhập toàn quyền, gồm tài khoản dùng cho GitHub Actions; phải phân quyền trước khi có `prod`.

Sau khi áp dụng, job đối chiếu lịch sử changeset, chạy `verification.sql` ở chế độ chỉ đọc và so schema thật với schema chuẩn của gói. Có điểm lệch thì không ghi mốc.

Liquibase và container tạm của CI, triển khai, sao lưu chỉ dùng CPU cuối cùng của máy với ưu tiên thấp (`pipelines/database/db-container.sh`), để không làm dịch vụ khác quá hạn health check. Bước `docker build` không áp được giới hạn này.

## Trạng thái và bằng chứng

- Artifact `evidence/`: báo cáo JSON (người yêu cầu, người phê duyệt, bản sao lưu, lý do chấp nhận thao tác mất dữ liệu, kết quả), SQL xem trước, changeset trước/sau, `schema.diff`.
- Repo state, thư mục `databases/flex_core/<env>/`:
  - `last-success.json`: mốc hiện tại.
  - `pending.json`: đang áp dụng hoặc chờ đối soát; được đẩy lên Git trước khi chạy `liquibase update`. Bản sao lưu và lý do chấp nhận mất dữ liệu trong file này được giữ lại ở mốc sau `RECONCILE` hoặc `RESUME`; `backup` luôn là bản trước thay đổi đầu tiên.
  - `verified/<phiên bản>.json`: bản đã xác minh ở môi trường này, dùng để xét bản được lên môi trường kế tiếp.
- `releases/<phiên bản>/release.json`, `schema.sql`: bản phát hành bất biến.
- `ci/last-ci.json`: gói CI gần nhất, để tái sử dụng image khi nội dung không đổi.
- Tag `deployed/flex_core/<env>/<commit12>` trên `flex-database`: bất biến. CI và PR dùng tag để chặn sửa migration đã triển khai. CI dừng nếu có tag của một môi trường mà repo state thiếu mốc.

## Xử lý lần chạy lỗi

Mỗi lỗi in kèm `Bước tiếp theo:`. Dùng lại đúng `ARTIFACT_VERSION` của lần lỗi, trừ khi dùng gói sửa: `RESUME` chỉ nhận gói khác khi lần trước đã chạy đủ changeset và commit của gói đó là hậu duệ của commit đang chờ.

| Tình huống | Cách xử lý |
| --- | --- |
| Chưa có changeset nào chạy | `RECONCILE` xóa `pending.json`, sau đó `UPDATE` lại |
| Đã chạy đủ, lỗi ở bước ghi Git hoặc đẩy tag | Khắc phục GitHub, chạy `RECONCILE`; migration không chạy lại |
| Chạy dở | Xem changeset lỗi, sửa nguyên nhân rồi `RESUME` |
| Database có lịch sử nhưng thiếu mốc | `PREVIEW`, đối chiếu changeset, rồi `RECONCILE` |
| Đã chạy đủ nhưng schema lệch schema chuẩn hoặc `verification.sql` không đạt | Xem `evidence/schema.diff`. Thêm changeset sửa, chạy CI rồi `RESUME` với phiên bản mới (log ghi `UPDATE` nếu không còn gì chờ đối soát). Nếu lệch do sửa tay thì hoàn tác rồi `RECONCILE` với `ARTIFACT_VERSION` cũ |
| Danh sách `ARTIFACT_VERSION` rỗng hoặc chỉ có `LOI-DOC-DANH-SACH-...` | Duyệt cả script chính và script dự phòng ở Manage Jenkins → In-process Script Approval (làm lại mỗi khi script trong `job-dsl/database.groovy` đổi), rồi mở lại form |
| Danh sách chỉ có `CHUA-CO-BAN-PHAT-HANH` | Chạy CI; CI dựng lại danh sách từ repo state |
| Chưa có mốc nào nên CI dừng | Chạy CI với `DB_BASELINE_REFS` là commit đã triển khai gần nhất |
| Có schema nhưng không có lịch sử Liquibase | Xác định baseline riêng, không chạy `UPDATE` |

## Khôi phục từ bản sao lưu

Bản sao lưu nằm tại `$JENKINS_HOME/flex-database/backups/<env>/`, giữ 5 bản mới nhất, chỉ tài khoản chạy Jenkins đọc được và không đưa vào artifact. Chúng tách khỏi PVC PostgreSQL nhưng cùng ổ đĩa máy chủ, nên chưa bảo vệ được khi hỏng cả máy.

Ưu tiên changeset sửa lỗi; chỉ khôi phục khi mất hoặc hỏng dữ liệu:

1. Dừng service đang ghi vào database và chọn file theo `backup.file` trong `last-success.json` hoặc `pending.json`.
2. Kiểm tra `sha256sum --check <file>.sha256`.
3. Khôi phục vào một database mới bằng `pg_restore` cùng phiên bản với server, dùng `--no-owner --no-privileges --exit-on-error` dưới role `flex_core_migrator`.
4. Kiểm tra dữ liệu, rồi mới đổi tên database để thay thế. OID thay đổi nên mốc cũ sẽ bị từ chối; sửa mốc trong repo state theo hướng dẫn của lỗi.
