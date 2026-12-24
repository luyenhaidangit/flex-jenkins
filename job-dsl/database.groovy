folder('database') {
    displayName('Database')
    description('Kiểm tra, phát hành và nâng cấp database Flex.')
}

['ci', 'deploy', 'pr'].each { action ->
    pipelineJob("database/flex-database-${action}") {
        description((action == 'pr' ? '''
            Kiểm tra pull request của flex-database trên agent database-pr cô lập.

            CÁCH CHẠY
            - Truyền PR_NUMBER (số nguyên dương) của pull request trên repo flex-database.

            KẾT QUẢ
            - Checkout nhánh PR và chạy kiểm thử migration cùng PostgreSQL phiên bản khớp manifest flex-k8s.
            - Không đẩy image và không triển khai lên database dùng chung.

            YÊU CẦU
            - Agent Linux riêng có label database-pr, tách biệt khỏi master, Docker socket, OpenBao và mạng database.
            - Cài sẵn Node.js, Liquibase/JDBC, POSTGRES_BIN khớp phiên bản và credential github-ssh.
        ''' : action == 'ci' ? '''
            Kiểm thử nhánh main của flex-database và đóng gói image migration bất biến.

            CÁCH CHẠY
            - Tự động kích hoạt qua GitHub Actions workflow (notify-jenkins) khi push vào main kèm TRIGGER_REPO và TRIGGER_COMMIT, hoặc chạy thủ công (để trống = lấy HEAD main).

            KẾT QUẢ
            - Lưu release/release.json (gồm databaseCommit, pipelineCommit, platformCommit, postgresImageDigest) và đẩy Docker image khi nội dung artifact thay đổi.
            - Không tự động triển khai; chạy database/flex-database-deploy thủ công sau khi xem trước (PREVIEW).

            YÊU CẦU
            - Credential github-ssh để checkout flex-jenkins, flex-k8s và flex-database.
            - Credential dockerhub-creds để đẩy image migration.
            - Credential db-state-git-ssh (Deploy Key có quyền ghi) cho repo Private Git State (FLEX_DB_STATE_REPO).
        ''' : '''
            Áp dụng hoặc đối soát gói migration flex_core từ một build CI đã kiểm thử.

            CÁCH CHẠY
            - Chọn ENVIRONMENT (dev, uat, prod; mặc định dev) làm môi trường database đích.
            - Nhập CI_BUILD là số build của database/flex-database-ci.
            - Chọn MODE: PREVIEW (mặc định, chỉ xem trước), UPDATE (áp dụng), RECONCILE (đối soát lần chạy cũ) hoặc RESUME (chạy tiếp gói bị gián đoạn).

            KẾT QUẢ
            - Luôn chạy bước xem trước và lưu artifact evidence/* trước khi thực thi thay đổi.
            - MODE RECONCILE và RESUME dừng chờ phê duyệt thủ công trước khi áp dụng.

            YÊU CẦU
            - Job database/flex-database-ci đã tạo release/release.json cho số build tương ứng.
            - Biến FLEX_DB_HOST, FLEX_DB_PORT và mật khẩu flex_core_db_password qua OpenBao.
            - Credential db-state-git-ssh (Deploy Key có quyền ghi) cho repo Private Git State (FLEX_DB_STATE_REPO).
        ''').stripIndent().trim())
        if (action == 'ci') {
            parameters {
                stringParam('TRIGGER_REPO', '', 'Repo kích hoạt (flex-database, flex-k8s hoặc flex-jenkins)')
                stringParam('TRIGGER_COMMIT', '', 'SHA commit (40 ký tự hex) kích hoạt CI')
            }
        } else if (action == 'deploy') {
            parameters {
                choiceParam('ENVIRONMENT', ['dev', 'uat', 'prod'], 'Môi trường database đích')
                stringParam('CI_BUILD', '', 'Số build của database/flex-database-ci')
                choiceParam('MODE', ['PREVIEW', 'UPDATE', 'RECONCILE', 'RESUME'], 'Hành động triển khai')
            }
        } else if (action == 'pr') {
            parameters {
                stringParam('PR_NUMBER', '', 'Số pull request của flex-database')
            }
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
                scriptPath("pipelines/database/${action}.Jenkinsfile")
            }
        }
    }
}
