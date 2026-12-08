// Dự án khách hàng misa: folder và các pipeline của nền tảng Flex.
// Thêm khách hàng mới = thêm một file job-dsl/<khách-hàng>.groovy theo mẫu này (folder trước, rồi các job bên trong). Chỉ tạo folder khi có job.
def project = 'misa'

folder(project) {
  displayName('MISA') // Tên hiển thị trên giao diện; tên folder (URL) vẫn là misa để khớp quy ước kebab-case và không tạo folder mới.
  description('''
    Pipeline các dịch vụ dự án MISA.

    - flex-api-gateway: Multibranch, chỉ nhánh main.
    - flex-auth-service, flex-ai-gateway: Pipeline lấy Jenkinsfile từ nhánh main của repo cùng tên.
  '''.stripIndent().trim())
}

// flex-api-gateway chạy Multibranch (thử nghiệm): chỉ nhận nhánh main, không build PR. Quét repo bằng github-token, checkout bằng github-ssh.
// Không đặt periodicFolderTrigger: quét repo (Scan Repository) làm tay, hoặc thêm webhook GitHub sau.
multibranchPipelineJob("${project}/flex-api-gateway") {
  description('''
    Build image flex-api-gateway từ nhánh main và push lên Docker Hub.

    CHẾ ĐỘ CHẠY
    - Chỉ quét nhánh main; không build Pull Request.
    - Không quét tự động: chạy Scan Repository bằng tay (hoặc thêm webhook GitHub sau). Build with Parameters trên nhánh main.
    - Tham số TARGET_ENV (dev, uat, prod), MAJOR, MINOR; PROD_PATCH bắt buộc khi TARGET_ENV=prod.
    - Phiên bản: prod là MAJOR.MINOR.PROD_PATCH, môi trường khác là MAJOR.MINOR.<số build>-<môi trường>.
    - DEPLOY bật (mặc định) thì push image; tắt thì chỉ build image trên Jenkins.

    RÀNG BUỘC VÀ PHẠM VI
    - Các Stage Build, Test, Quality & Security hiện chưa làm gì.
    - Jenkinsfile chỉ publish image, không có bước triển khai lên cụm.
    - Mỗi lần chỉ một build chạy, tối đa 60 phút; nhánh bị xoá chỉ giữ 10 mục cũ.

    ĐIỀU KIỆN TIÊN QUYẾT
    - Credential Jenkins: github-token (quét repo), github-ssh (checkout), dockerhub-creds (push image).
  '''.stripIndent().trim())
  branchSources {
    github {
      id('flex-api-gateway')
      repoOwner('luyenhaidangit')
      repository('flex-api-gateway')
      scanCredentialsId('github-token')
      checkoutCredentialsId('github-ssh')
      includes('main')
      buildOriginBranch(true)
      buildOriginBranchWithPR(false)
    }
  }
  factory {
    workflowBranchProjectFactory {
      scriptPath('Jenkinsfile')
    }
  }
  orphanedItemStrategy {
    discardOldItems {
      numToKeep(10)
    }
  }
}

// Mỗi pipeline lấy Jenkinsfile từ repo cùng tên trên nhánh main; tên job = tên repo.
['flex-ai-gateway', 'flex-auth-service'].each { repo ->
  pipelineJob("${project}/${repo}") {
    description("""
      Chạy Jenkinsfile ở thư mục gốc của repo ${repo}, nhánh main.

      CHẾ ĐỘ CHẠY
      - Không có trigger khai báo ở job; tham số và hành vi từng Stage do Jenkinsfile của repo quyết định.

      RÀNG BUỘC VÀ PHẠM VI
      - Job chỉ trỏ tới Jenkinsfile; sửa quy trình build thì sửa trong repo ${repo}.

      ĐIỀU KIỆN TIÊN QUYẾT
      - Credential Jenkins: github-ssh (checkout).
      - Các credential khác (ví dụ dockerhub-creds) do Jenkinsfile của repo khai báo.
    """.stripIndent().trim())
    definition {
      cpsScm {
        scm {
          git {
            remote {
              url("git@github.com:luyenhaidangit/${repo}.git")
              credentials('github-ssh')
            }
            branch('main')
          }
        }
        scriptPath('Jenkinsfile')
      }
    }
  }
}
