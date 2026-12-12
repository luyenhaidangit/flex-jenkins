// Cập nhật tài khoản vận hành host flex-ops (launcher, sudoers) sau khi setup/05-init-host-ops.sh đổi, thay cho chạy tay trên server.
// Mặc định APPLY=false: chỉ kiểm tra (--check, chỉ đọc). APPLY=true: chạy --keep-key (giữ khoá đang có, ghi lại launcher/sudoers).
// Điều kiện: launcher flex-host-transaction đã được cài bằng tay một lần qua setup/05-init-host-ops.sh.
// Thao tác lên host đi qua SSH bằng tài khoản flex-ops (không phải root) với credential host-ops-*.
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

    parameters {
        booleanParam(
            name: 'APPLY',
            defaultValue: false,
            description: 'Chạy setup/05-init-host-ops.sh --keep-key (ghi lại launcher và sudoers). Mặc định tắt = chỉ kiểm tra (--check)'
        )
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('Cập nhật và kiểm tra / áp dụng flex-ops') {
            steps {
                runOnHost(params.APPLY ? 'ops-sync apply' : 'ops-sync check')
            }
        }
    }
}

def runOnHost(String action) {
    def runner = load 'shared/host-runner/hostRunner.groovy'
    runner.run(action)
}
