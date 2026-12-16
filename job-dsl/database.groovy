folder('database') {
    description('Kiểm tra, phát hành và nâng cấp database Flex.')
}

['ci', 'deploy', 'pr'].each { action ->
    pipelineJob("database/flex-database-${action}") {
        description(action == 'pr' ? 'Kiểm tra pull request trên agent database-pr cô lập.' : action == 'ci'
            ? 'Kiểm thử main và lưu gói migration đã xác minh. DEV tự động khi đã bật trong cấu hình controller.'
            : 'Chọn build CI và đích đã cấu hình. PREVIEW là mặc định. UPDATE áp dụng thay đổi. RECONCILE đối soát lần chạy cũ. RESUME tiếp tục đúng gói bị gián đoạn sau phê duyệt.')
        if (action == 'deploy') {
            parameters {
                stringParam('CI_BUILD', '', 'Số build của database/flex-database-ci')
                choiceParam('TARGET', ['DEV', 'TEST', 'STAGING', 'PROD'], 'Môi trường database đã cấu hình')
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
