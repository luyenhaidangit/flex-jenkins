// Job hạ tầng chung của Flex (không thuộc khách hàng nào).
// Mô tả job viết dạng văn bản thuần (Jenkins chưa bật Safe HTML): Tóm tắt, Chế độ chạy, Ràng buộc và phạm vi, Điều kiện tiên quyết.
folder('infra') {
  displayName('Hạ tầng')
  description('''
    Job vận hành hạ tầng dùng chung của Flex, không thuộc khách hàng nào.

    - openbao-sync: đồng bộ khoá vào OpenBao và gia hạn token vận hành.
    - k8s-secret-sync: đồng bộ mật khẩu PostgreSQL từ OpenBao sang k3s.
    - nginx-deploy: áp dụng thay đổi Nginx lên Host Ubuntu.
    - host-bootstrap: kiểm tra sức khoẻ và chuẩn hoá Host Ubuntu.
    - host-ops-sync: cập nhật tài khoản vận hành flex-ops trên host.
    - install-tools: cài Liquibase trên host.
    - compose-deploy: triển khai dịch vụ Docker Compose trong project flex-platform lên production.
    - workstation-sync: cập nhật code mới nhất của flex-workstation và các repo con trên host.
  '''.stripIndent().trim())
}

pipelineJob('infra/install-tools') {
  description('''
    Chọn INSTALL_LIQUIBASE để cài Liquibase 5.0.2 và PostgreSQL JDBC 42.7.7 trên host Ubuntu, kiểm tra phiên bản và driver. Chỉ chạy thủ công.
    Mặc định không chọn công cụ nào; job không cài gì nếu không chọn.
    Cần Java 17 trở lên trên host, launcher giao dịch và credential host-ops-*. Không chạy migration.
    Nếu đã có cài đặt khác, job dừng và không ghi đè.
    Jenkins gửi script qua SSH; host đối chiếu checksum đã cài trong launcher.
    Khi script thay đổi, chạy infra/host-ops-sync với APPLY=true trước khi chạy job.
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
      scriptPath('pipelines/infra/install-tools/Jenkinsfile')
    }
  }
}

pipelineJob('infra/compose-deploy') {
  description('''
    Triển khai một dịch vụ của Docker Compose project flex-platform lên production.

    Chế độ chạy
    - PULL_IMAGE (mặc định): tải đúng image hoặc digest được khai báo.
    - BUILD_ON_SERVER: build trên host từ commit nguồn đã ghim.

    Phạm vi
    - Chỉ cập nhật SERVICE có label cho phép chế độ đã chọn. Nginx và Jenkins có quy trình riêng.
    - Chờ khóa checkout dùng chung và kiểm tra dependency, image và trạng thái service.

    Điều kiện tiên quyết
    - Launcher giao dịch đã được cài và kiểm tra bằng setup/05-init-host-ops.sh.
    - Jenkins có credential github-ssh, host-ops-ssh, host-ops-host, host-ops-port và host-ops-known-host.
  '''.stripIndent().trim())
  parameters {
    stringParam('SERVICE', '', 'Tên service được phép triển khai trong project flex-platform.')
    choiceParam('DEPLOY_MODE', ['PULL_IMAGE', 'BUILD_ON_SERVER'], 'Lấy image đã khai báo hoặc build theo commit nguồn đã ghim.')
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
      scriptPath('pipelines/infra/compose-deploy.Jenkinsfile')
      lightweight(true)
    }
  }
}

// Thêm khoá khai báo trong secrets.list vào OpenBao (value CHANGE_ME, không ghi đè value đã có) và gia hạn token vận hành; Jenkinsfile lấy từ repo flex-jenkins. Tự chạy theo commit và theo lịch ngày, không nhập token.
pipelineJob('infra/openbao-sync') {
  description('''
    Đồng bộ các khoá khai báo trong secrets.list vào OpenBao và gia hạn token vận hành.

    CHẾ ĐỘ CHẠY
    - Tự chạy khi main có commit mới (poll khoảng 5 phút) và mỗi ngày một lần để gia hạn token.
    - Bấm Build tay được; job không có tham số nhập.
    - Trigger khai báo trong Jenkinsfile nên chỉ có hiệu lực sau lần build đầu tiên.

    RÀNG BUỘC VÀ PHẠM VI
    - Chỉ thêm khoá còn thiếu với giá trị CHANGE_ME, không ghi đè giá trị đã có. Nhập giá trị thật là bước riêng của người vận hành.
    - Gia hạn các token vận hành (đồng bộ, Jenkins, code-server và các token dịch vụ khác).
    - Token đồng bộ nằm trên host, Jenkins không giữ và không in ra log.
    - OpenBao đang sealed thì job lỗi; unseal rồi chạy lại.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Launcher flex-host-transaction trên host (cài bằng setup/05-init-host-ops.sh).
    - OpenBao đã unseal.
    - Credential Jenkins: github-ssh, host-ops-ssh, host-ops-host, host-ops-port, host-ops-known-host.
  '''.stripIndent().trim())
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
      scriptPath('pipelines/infra/openbao-sync.Jenkinsfile')
    }
  }
}

// Áp dụng thay đổi Nginx lên Host Ubuntu theo 3 chế độ (static / reload / recreate); Jenkinsfile lấy từ repo flex-jenkins. Chạy tay.
pipelineJob('infra/nginx-deploy') {
  description('''
    Áp dụng thay đổi Nginx lên Host Ubuntu sau khi đã push main, rồi kiểm tra Nginx phản hồi.

    CHẾ ĐỘ CHẠY (tham số MODE, chạy tay bằng Build with Parameters)
    - static: chỉ git pull trên host. Dùng khi chỉ đổi html/.
    - reload: git pull, chạy nginx -t rồi reload, không gián đoạn. Dùng khi đổi sites/ hoặc snippets/.
    - recreate: git pull rồi tạo lại container Nginx, gián đoạn ngắn. Dùng khi đổi default.conf, docker-compose.nginx.yml hoặc NGINX_ENV.

    RÀNG BUỘC VÀ PHẠM VI
    - Mọi chế độ đều kết thúc bằng Smoke Test: Nginx phải trả HTTP 200 ở stub_status, thử lại tối đa khoảng 30 giây, không đạt thì job lỗi.
    - Không tự rollback: sửa cấu hình rồi chạy lại.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Đã push thay đổi lên main của flex-environment.
    - Launcher flex-host-transaction trên host (cài bằng setup/05-init-host-ops.sh).
    - Credential Jenkins: github-ssh, host-ops-ssh, host-ops-host, host-ops-port, host-ops-known-host.
  '''.stripIndent().trim())
  parameters {
    choiceParam('MODE', ['static', 'reload', 'recreate'], 'static: chỉ git pull. reload: nginx -t rồi reload. recreate: tạo lại container Nginx.')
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
      scriptPath('pipelines/infra/nginx-deploy.Jenkinsfile')
    }
  }
}

// Cập nhật tài khoản vận hành host flex-ops (launcher, sudoers) sau khi setup/05-init-host-ops.sh đổi; Jenkinsfile lấy từ repo flex-jenkins. Chạy tay.
pipelineJob('infra/host-ops-sync') {
  description('''
    Chạy lại setup/05-init-host-ops.sh trên host để kiểm tra hoặc cập nhật tài khoản vận hành flex-ops (launcher, sudoers).

    CHẾ ĐỘ CHẠY
    - Mặc định (APPLY tắt): chỉ kiểm tra bằng --check, không ghi gì lên host.
    - Bật APPLY: chạy --keep-key, giữ khoá đang có và ghi lại launcher, sudoers.

    RÀNG BUỘC VÀ PHẠM VI
    - Job không tự cài launcher lần đầu được.
    - Chỉ chạy được các launcher đã khai báo trong sudoers; thay đổi sudoers có hiệu lực từ lần chạy sau.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Launcher flex-host-ops đã cài tay một lần: sudo bash setup/05-init-host-ops.sh --keep-key.
    - Credential Jenkins: github-ssh, host-ops-ssh, host-ops-host, host-ops-port, host-ops-known-host.
  '''.stripIndent().trim())
  parameters {
    booleanParam('APPLY', false, 'Chạy --keep-key ghi lại launcher và sudoers (mặc định tắt = chỉ kiểm tra)')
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
      scriptPath('pipelines/infra/host-ops-sync.Jenkinsfile')
    }
  }
}

// Đồng bộ mật khẩu PostgreSQL từ OpenBao vào Secret postgres-secret trong k3s; Jenkinsfile lấy từ repo flex-jenkins. Chạy tay.
pipelineJob('infra/k8s-secret-sync') {
  description('''
    Đồng bộ 4 mật khẩu PostgreSQL từ OpenBao (flex/postgres) sang Secret postgres-secret (namespace default) trên k3s.

    CHẾ ĐỘ CHẠY
    - Mặc định (APPLY tắt): so sánh từng key và báo chưa có Secret, thiếu key, khớp hoặc lệch. Không ghi vào cụm.
    - Bật APPLY: tạo Secret hoặc cập nhật các key lệch.

    RÀNG BUỘC VÀ PHẠM VI
    - Từ chối ghi khi còn giá trị rỗng hoặc CHANGE_ME.
    - Không khởi động lại Pod và không đổi mật khẩu trong database. Hai việc này (khởi động lại Pod, chạy postgres-bootstrap) làm riêng khi cần.
    - OpenBao đang sealed hoặc không kết nối được thì job dừng, không ghi gì vào cụm.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Chạy infra/openbao-sync trước để tạo reader k8s-sync (Docker secret k8s_sync_vault).
    - Credential Jenkins: github-ssh, k3s-secret-sync-kubeconfig.
  '''.stripIndent().trim())
  parameters {
    booleanParam('APPLY', false, 'Ghi Secret postgres-secret trong k3s (mặc định tắt = chỉ kiểm tra)')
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
      scriptPath('pipelines/infra/k8s-secret-sync.Jenkinsfile')
    }
  }
}

// Bảng điều khiển sức khoẻ & chuẩn hoá Host Ubuntu theo 4 Stage (RAM/CPU, Swap 4 GiB & sysctl, Ổ đĩa & Docker cache, Dịch vụ nền).
pipelineJob('infra/host-bootstrap') {
  description('''
    Kiểm tra sức khoẻ Host Ubuntu theo từng Stage: RAM/CPU, Swap 4 GiB và sysctl, ổ đĩa và cache Docker, dịch vụ nền (container, OpenBao, Nginx, k3s).

    CHẾ ĐỘ CHẠY
    - Mặc định (cả lần chạy theo lịch mỗi ngày): chỉ đọc và kiểm tra, không sửa host. Mục chưa đạt đánh dấu Stage lỗi, build thành UNSTABLE nhưng vẫn chạy hết các Stage sau.
    - Bật APPLY_SWAP: tạo /swapfile 4 GiB, ghi /etc/fstab và đặt vm.swappiness=10.
    - Bật PRUNE_DOCKER: dọn image không dùng quá 7 ngày và build cache dư (giữ lại 5 GB). Khi bật, Stage ổ đĩa chỉ dọn chứ không kiểm tra ngưỡng.

    RÀNG BUỘC VÀ PHẠM VI
    - Không bao giờ đụng volume Docker.
    - Bật APPLY_SWAP thì lỗi git pull trên host làm dừng job, để không chạy mã cũ với quyền cao.
    - Không cài lại hay khởi động lại dịch vụ; xử lý cảnh báo là việc riêng.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Launcher flex-host-transaction trên host (cài bằng setup/05-init-host-ops.sh).
    - Credential Jenkins: github-ssh, host-ops-ssh, host-ops-host, host-ops-port, host-ops-known-host.
  '''.stripIndent().trim())
  parameters {
    booleanParam('APPLY_SWAP', false, 'Tạo /swapfile 4 GiB, ghi /etc/fstab và đặt vm.swappiness=10 trên Host Ubuntu (mặc định tắt = chỉ kiểm tra)')
    booleanParam('PRUNE_DOCKER', false, 'Dọn Docker image không dùng (>7 ngày) và build cache dư (giữ lại 5 GB, tuyệt đối không đụng volume)')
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
      scriptPath('pipelines/infra/host-bootstrap.Jenkinsfile')
    }
  }
}

// Cập nhật code mới nhất của flex-workstation và mọi repo con đã clone trên Host Ubuntu qua pull-all.sh; Jenkinsfile lấy từ repo flex-jenkins.
pipelineJob('infra/workstation-sync') {
  description('''
    Cập nhật code mới nhất của flex-workstation và mọi repo con đã clone trên Host Ubuntu (chạy core/setup/sync-workspace/pull-all.sh).

    CHẾ ĐỘ CHẠY
    - Tự chạy mỗi ngày một lần theo lịch (khoảng 4 giờ) và bấm Build tay được bất kỳ lúc nào; job không có tham số.

    RÀNG BUỘC VÀ PHẠM VI
    - Chỉ cập nhật bằng fast-forward (git fetch --prune + git pull --ff-only) dưới quyền chủ sở hữu clone.
    - Bỏ qua và cảnh báo repo có thay đổi local hoặc chưa được clone (không tự clone repo thiếu, không ghi đè thay đổi local).
    - Bất kỳ repo nào pull lỗi làm job thất bại để người vận hành kiểm tra.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Đã cập nhật launcher flex-host-transaction qua job infra/host-ops-sync (APPLY=true).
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
      scriptPath('pipelines/infra/workstation-sync.Jenkinsfile')
      lightweight(true)
    }
  }
}
