// Công cụ và đồng bộ dùng chung của Flex (không thuộc khách hàng nào và không phải thao tác dựng/triển khai host trong infra).
// Mô tả job viết dạng văn bản thuần (Jenkins chưa bật Safe HTML): Tóm tắt, Cách chạy, Kết quả, Yêu cầu.
folder('common') {
  displayName('Common')
  description('''
    Các job công cụ và đồng bộ dùng chung của Flex.

    - openbao-sync: đồng bộ khoá vào OpenBao và gia hạn token vận hành.
    - k8s-secret-sync: đồng bộ mật khẩu PostgreSQL từ OpenBao sang k3s.
    - install-tools: cài Liquibase trên host.
    - workstation-sync: cập nhật code mới nhất của flex-workstation và các repo con trên host.
  '''.stripIndent().trim())
}

pipelineJob('common/install-tools') {
  description('''
    Cài và kiểm tra Liquibase 5.0.2 cùng PostgreSQL JDBC 42.7.7 trên host Ubuntu.

    CÁCH CHẠY
    - Chạy thủ công, chọn INSTALL_LIQUIBASE để cài. Mặc định không chọn công cụ nào.

    KẾT QUẢ
    - Kiểm tra phiên bản và driver; không chạy migration.
    - Nếu đã có cài đặt khác, job dừng và không ghi đè.
    - Jenkins gửi script qua SSH; host đối chiếu checksum đã cài trong launcher.

    YÊU CẦU
    - Java 17 trở lên hoặc apt-get để cài OpenJDK 17, launcher giao dịch và credential host-ops-*.
    - Khi script thay đổi, cập nhật checksum trong flex-environment/setup/init-host-ops.sh, rồi chạy infra/jenkins-host-access.
  '''.stripIndent().trim())
  parameters {
    booleanParam('INSTALL_LIQUIBASE', false, 'Cài và kiểm tra Liquibase trên host')
  }
  definition {
    cpsScm {
      scm {
        git {
          remote {
            url('git@github.com:luyenhaidangit/flex-jenkins.git')
            credentials('github-ssh')
          }
          branch('main')
        }
      }
      scriptPath('pipelines/common/install-tools/Jenkinsfile')
    }
  }
}

// Thêm khoá khai báo trong secrets.list vào OpenBao (value CHANGE_ME, không ghi đè value đã có) và gia hạn token vận hành; Jenkinsfile lấy từ repo flex-jenkins. GitHub Actions gọi khi danh sách khoá đổi và chạy theo lịch mỗi 12 giờ, không nhập token.
pipelineJob('common/openbao-sync') {
  description('''
    Đồng bộ các khoá khai báo trong secrets.list vào OpenBao, tạo token đọc theo readers.list và gia hạn token vận hành. Chạy hoàn toàn trong Jenkins.

    CÁCH CHẠY
    - Chạy ngay khi push secrets.list hoặc readers.list lên main của flex-environment (GitHub Actions gọi job), và mỗi 12 giờ một lần để gia hạn token.
    - Bấm Build tay được; job không có tham số nhập.

    KẾT QUẢ
    - Chỉ thêm khoá còn thiếu với giá trị CHANGE_ME, không ghi đè giá trị đã có. Nhập giá trị thật là bước riêng của người vận hành.
    - Tạo policy, token và file .secrets/<service>_vault/vault cho reader; ghi Secret external-secrets/openbao-reader vào k3s khi token đổi.
    - Gia hạn các token vận hành (đồng bộ, Jenkins và từng reader); token không in ra log.
    - OpenBao đang sealed thì job lỗi; unseal rồi chạy lại.

    CÒN LÀM TAY
    - Khởi tạo, unseal OpenBao và `sudo bash scripts/openbao/bao-init.sh --setup` (khi token đồng bộ hết hạn hoặc bị thu hồi).
    - Server mới: điền value thật ở UI OpenBao cho các secret jenkins, dockerhub, github do --setup tạo và chạy `sudo bash scripts/k3s-sync-kubeconfig.sh` trước khi bật Jenkins.

    YÊU CẦU
    - Jenkins mount .secrets của flex-environment tại /run/flex-secrets.
    - Credential Jenkins: github-ssh, k3s-secret-sync-kubeconfig (chưa điền thì bỏ qua bước k3s kèm cảnh báo).
    - Argo CD đã Sync manifests/openbao-reader của flex-k8s.

    QUAY LẠI CÁCH CŨ
    - Revert commit chuyển job ở flex-jenkins, nhưng trước đó revert commit gỡ đường chạy trên host ở flex-environment và chạy job infra/jenkins-host-access để cài lại launcher.
  '''.stripIndent().trim())
  triggers {
    cron('H H/12 * * *')
  }
  definition {
    cpsScm {
      scm {
        git {
          remote {
            url('git@github.com:luyenhaidangit/flex-jenkins.git')
            credentials('github-ssh')
          }
          branch('main')
        }
      }
      scriptPath('pipelines/common/openbao-sync/Jenkinsfile')
    }
  }
}

// Đồng bộ mật khẩu PostgreSQL từ OpenBao vào Secret postgres-secret trong k3s; Jenkinsfile lấy từ repo flex-jenkins. Chạy tay.
pipelineJob('common/k8s-secret-sync') {
  description('''
    Đồng bộ mật khẩu PostgreSQL từ OpenBao (flex/postgres) sang Secret postgres-secret (namespace default) trên k3s.

    CÁCH CHẠY
    - Mặc định (APPLY tắt): so sánh từng key và báo chưa có Secret, thiếu key, khớp hoặc lệch. Không ghi vào cụm.
    - Bật APPLY: tạo Secret hoặc cập nhật các key lệch.
    - Bật INCLUDE_FLEX_CORE để đồng bộ cả mật khẩu của flex_core.

    KẾT QUẢ
    - Từ chối ghi khi còn giá trị rỗng hoặc CHANGE_ME.
    - Không khởi động lại Pod và không đổi mật khẩu trong database. Hai việc này (khởi động lại Pod, chạy postgres-bootstrap) làm riêng khi cần.
    - OpenBao đang sealed hoặc không kết nối được thì job dừng, không ghi gì vào cụm.

    YÊU CẦU
    - Chạy common/openbao-sync trước để tạo reader k8s-sync (file .secrets/k8s_sync_vault/vault).
    - Credential Jenkins: github-ssh, k3s-secret-sync-kubeconfig.
  '''.stripIndent().trim())
  parameters {
    booleanParam('APPLY', false, 'Ghi Secret postgres-secret trong k3s (mặc định tắt = chỉ kiểm tra)')
    booleanParam('INCLUDE_FLEX_CORE', false, 'Đồng bộ thêm FLEX_CORE_DB_PASSWORD từ OpenBao')
  }
  definition {
    cpsScm {
      scm {
        git {
          remote {
            url('git@github.com:luyenhaidangit/flex-jenkins.git')
            credentials('github-ssh')
          }
          branch('main')
        }
      }
      scriptPath('pipelines/common/k8s-secret-sync/Jenkinsfile')
    }
  }
}

// Cập nhật code mới nhất của flex-workstation và mọi repo con đã clone trên Host Ubuntu qua pull-all.sh; Jenkinsfile lấy từ repo flex-jenkins.
pipelineJob('common/workstation-sync') {
  description('''
    Cập nhật code mới nhất của flex-workstation và mọi repo con đã clone trên Host Ubuntu (chạy core/setup/sync-workspace/pull-all.sh).

    CÁCH CHẠY
    - Tự chạy mỗi ngày một lần theo lịch (khoảng 4 giờ) và bấm Build tay được bất kỳ lúc nào; job không có tham số.

    KẾT QUẢ
    - Chỉ cập nhật bằng fast-forward (git fetch --prune + git pull --ff-only) dưới quyền chủ sở hữu clone.
    - Bỏ qua và cảnh báo repo có thay đổi local hoặc chưa được clone (không tự clone repo thiếu, không ghi đè thay đổi local).
    - Bất kỳ repo nào pull lỗi làm job thất bại để người vận hành kiểm tra.

    YÊU CẦU
    - Đã cập nhật launcher flex-host-transaction qua job infra/jenkins-host-access.
    - Bản clone flex-workstation nằm cạnh hoặc bao ngoài flex-environment trên host, cùng chủ sở hữu.
    - Credential Jenkins: github-ssh, host-ops-ssh, host-ops-host, host-ops-port, host-ops-known-host.
  '''.stripIndent().trim())
  triggers {
    cron('H 4 * * *')
  }
  definition {
    cpsScm {
      scm {
        git {
          remote {
            url('git@github.com:luyenhaidangit/flex-jenkins.git')
            credentials('github-ssh')
          }
          branch('main')
        }
      }
      scriptPath('pipelines/common/workstation-sync/Jenkinsfile')
      lightweight(true)
    }
  }
}
