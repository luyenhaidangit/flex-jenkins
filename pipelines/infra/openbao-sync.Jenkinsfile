// Đồng bộ khoá trong mounts/openbao/secrets.list vào OpenBao và gia hạn token vận hành (scripts/openbao-sync.sh chạy trên host).
// GitHub Actions của flex-environment (openbao-sync.yml) gọi ngay khi push mounts/openbao/*.list lên main; ngoài ra chạy mỗi ngày một lần để gia hạn token vận hành (token đồng bộ chỉ sống 30 ngày);
// vẫn bấm Build tay được. Job cập nhật clone và đồng bộ OpenBao trong cùng giao dịch trên host.
// Không nhập token: token đồng bộ nằm trong .secrets/ của host (do `sudo bash scripts/bao-init.sh --setup` tạo), Jenkins chỉ SSH tới host bằng tài khoản flex-ops
// và gọi launcher flex-host-transaction; xem setup/init-host-ops.sh. Cần OpenBao đã unseal, nếu sealed thì job lỗi, unseal rồi chạy lại.
pipeline {
    agent { label 'master' }

    options {
        disableConcurrentBuilds()
        timestamps()
        ansiColor('xterm')
        buildDiscarder(logRotator(numToKeepStr: '30'))
        skipDefaultCheckout(true)
        timeout(time: 5, unit: 'MINUTES')
    }

    // Khai báo giống hệt ở job-dsl/common.groovy: thiếu ở đó thì Seed Job xóa lịch; thiếu ở đây thì build có thể gỡ lịch.
    triggers {
        cron('H 3 * * *')
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('Cập nhật và đồng bộ OpenBao') {
            steps {
                runOnHost('openbao-sync')
            }
        }
    }
}

def runOnHost(String action) {
    def runner = load 'shared/host-runner/hostRunner.groovy'
    runner.run(action)
}
