// Cập nhật code mới nhất của flex-workstation và mọi repo con đã clone trên Host Ubuntu (chạy core/setup/sync-workspace/pull-all.sh).
// Tự chạy mỗi ngày một lần theo lịch (khoảng 4 giờ) và bấm Build tay được bất kỳ lúc nào.
// Thao tác lên host đi qua SSH bằng tài khoản flex-ops (không phải root) với credential host-ops-*, gọi launcher flex-host-transaction; xem setup/05-init-host-ops.sh.
pipeline {
    agent { label 'master' }

    options {
        disableConcurrentBuilds()
        timestamps()
        ansiColor('xterm')
        buildDiscarder(logRotator(numToKeepStr: '30'))
        skipDefaultCheckout(true)
        timeout(time: 10, unit: 'MINUTES')
    }

    triggers {
        cron('H 4 * * *')
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('Cập nhật workstation và các repo con') {
            steps {
                hostOps('workstation-sync')
            }
        }
    }
}

def hostOps(String action) {
    def parts = action.tokenize(' ')
    def shared = load 'shared/host-ops/hostOps.groovy'
    shared.run(parts[0], parts.drop(1))
}
