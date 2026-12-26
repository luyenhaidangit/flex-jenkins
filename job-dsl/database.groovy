folder('database') {
    displayName('Database')
    description('Kiểm tra, phát hành và nâng cấp database Flex.')
}

['ci', 'deploy'].each { action ->
    pipelineJob("database/flex-database-${action}") {
        description((action == 'ci' ? '''
            Kiểm thử nhánh main của flex-database và đóng gói image migration bất biến.

            CÁCH CHẠY
            - Tự động kích hoạt qua GitHub Actions workflow (notify-jenkins) khi push vào main kèm TRIGGER_REPO và TRIGGER_COMMIT, hoặc chạy thủ công (để trống = lấy HEAD main).

            KẾT QUẢ
            - Lưu release/release.json (gồm phiên bản, databaseCommit, pipelineCommit, platformCommit, postgresImageDigest) và release/schema.sql, đẩy Docker image khi nội dung artifact thay đổi.
            - Phát hành releases/<phiên bản> vào repo state (phiên bản = <releaseVersion>-<shortSha>, thêm -r2 khi trùng tên khác nội dung).
            - Bản chưa xác minh ở dev, còn khớp đỉnh main, được tự triển khai lên dev; uat và prod do người vận hành chạy.

            YÊU CẦU
            - Credential github-ssh để checkout flex-jenkins, flex-k8s và flex-database.
            - Credential dockerhub-creds để đẩy image migration.
            - Credential db-state-git-ssh (Deploy Key có quyền ghi) cho repo Private Git State (FLEX_DB_STATE_REPO).
        ''' : '''
            Áp dụng hoặc đối soát một bản phát hành migration flex_core đã kiểm thử.

            CÁCH CHẠY
            - Chọn ENVIRONMENT (dev, uat, prod; mặc định dev) làm môi trường database đích.
            - Chọn ARTIFACT_VERSION (mặc định bản mới nhất). PINNED_VERSION thường để trống; chỉ nhập khi cần bản cũ hơn 20 bản trong danh sách.
            - Chọn MODE: UPDATE (mặc định, xem trước rồi áp dụng), PREVIEW (chỉ xem trước), RECONCILE (đối soát lần chạy cũ) hoặc RESUME (chạy tiếp gói bị gián đoạn).

            KẾT QUẢ
            - Luôn chạy bước xem trước và lưu artifact evidence/* trước khi thực thi thay đổi.
            - RECONCILE, RESUME và mọi lần UPDATE trên uat, prod dừng chờ phê duyệt (tối đa 15 phút).
            - uat, prod luôn sao lưu và khôi phục thử trước khi áp dụng; dev bật bằng BACKUP.
            - Khi xác minh đạt: ghi mốc vào repo state và đẩy tag deployed/flex_core/<môi trường>/<commit> lên flex-database.
            - Gói phải được xác minh ở dev trước khi lên uat, và ở uat trước khi lên prod.

            YÊU CẦU
            - Job database/flex-database-ci đã phát hành bản vào repo state.
            - Plugin uno-choice; hai script của ARTIFACT_VERSION đã được duyệt ở In-process Script Approval (chưa duyệt thì danh sách rỗng).
            - Biến FLEX_DB_DEV_HOST/PORT, FLEX_DB_UAT_HOST/PORT, FLEX_DB_PROD_HOST/PORT; mỗi môi trường một database riêng.
            - Khóa OpenBao (secret postgres): flex_core_db_password cho dev, flex_core_uat_db_password, flex_core_prod_db_password.
            - Credential db-state-git-ssh (Deploy Key có quyền ghi) cho repo Private Git State (FLEX_DB_STATE_REPO).
            - Credential github-ssh có quyền ghi flex-database để đẩy tag phát hành.
        ''').stripIndent().trim())
        if (action == 'ci') {
            parameters {
                stringParam('TRIGGER_REPO', '', 'Repo kích hoạt (flex-database, flex-k8s hoặc flex-jenkins)')
                stringParam('TRIGGER_COMMIT', '', 'SHA commit (40 ký tự hex) kích hoạt CI')
                stringParam('DB_BASELINE_REFS', '', 'Mốc bổ sung (SHA, cách nhau bằng dấu phẩy); chỉ cần khi chưa có mốc phát hành')
            }
        } else if (action == 'deploy') {
            parameters {
                choiceParam('ENVIRONMENT', ['dev', 'uat', 'prod'], 'Môi trường database đích')
                activeChoiceParam('ARTIFACT_VERSION') {
                    description('Bản phát hành đã kiểm thử, mới nhất trước')
                    choiceType('SINGLE_SELECT')
                    groovyScript {
                        script('''
                            def file = new File(jenkins.model.Jenkins.get().rootDir, 'flex-database/artifacts.txt')
                            def versions = file.exists() ? file.readLines().findAll { it } : []
                            return versions ? [versions[0] + ':selected'] + versions.drop(1) : ['CHUA-CO-BAN-PHAT-HANH:selected']
                        '''.stripIndent().trim())
                        fallbackScript("return ['LOI-DOC-DANH-SACH-kiem-tra-Script-Approval:selected']")
                    }
                }
                stringParam('PINNED_VERSION', '', 'Thường để trống; có giá trị thì được dùng thay ARTIFACT_VERSION (bản cũ ngoài danh sách)')
                choiceParam('MODE', ['UPDATE', 'PREVIEW', 'RECONCILE', 'RESUME'], 'Hành động triển khai')
                booleanParam('BACKUP', false, 'Sao lưu và khôi phục thử trước khi áp dụng trên dev; uat và prod luôn sao lưu')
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
