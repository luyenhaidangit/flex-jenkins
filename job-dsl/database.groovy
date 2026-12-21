folder('database') {
    description('Kiểm tra, phát hành và nâng cấp database Flex.')
}

pipelineJob('database/flex-database-webhook-sync') {
    description('''
        <p>Đồng bộ webhook push GitHub cho ba repo nguồn của database CI.</p>
        <p><b>CÁCH CHẠY</b></p><ul><li>Tự chạy hằng ngày; có thể chạy Build Now để đồng bộ ngay.</li></ul>
        <p><b>KẾT QUẢ</b></p><ul><li>Tạo hoặc cập nhật webhook; dừng khi có nhiều webhook cùng URL.</li><li>Lần đầu thành công xếp chạy database CI; CI có thể gọi deploy nếu bật tự động cập nhật.</li></ul>
        <p><b>YÊU CẦU</b></p><ul><li>Credential <code>github-token</code> có quyền quản lý webhook trên cả ba repo.</li><li>Jenkins URL là địa chỉ HTTPS GitHub truy cập được.</li></ul>
    '''.stripIndent().trim())
    triggers { cron('H 4 * * *') }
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
            scriptPath('pipelines/database/webhook-sync.Jenkinsfile')
        }
    }
}
queue('database/flex-database-webhook-sync')

['ci', 'deploy', 'pr'].each { action ->
    pipelineJob("database/flex-database-${action}") {
        description(action == 'pr' ? 'Kiểm tra pull request trên agent database-pr cô lập.' : action == 'ci'
            ? 'Kiểm thử main và lưu gói migration đã xác minh. Tự động nâng cấp khi FLEX_DB_AUTO_UPDATE=true trong cấu hình controller.'
            : 'Chọn build CI để nâng cấp flex_core. PREVIEW là mặc định. UPDATE áp dụng thay đổi. RECONCILE đối soát lần chạy cũ. RESUME tiếp tục đúng gói bị gián đoạn sau phê duyệt.')
        if (action == 'deploy') {
            parameters {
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
