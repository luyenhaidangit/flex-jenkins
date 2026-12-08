// Đồng bộ khoá trong mounts/openbao/secrets.list vào OpenBao và gia hạn token vận hành (scripts/openbao-sync.sh chạy trên host).
// Tự chạy khi main có commit mới (poll ~5 phút, không cần webhook vào Jenkins) và mỗi ngày một lần để gia hạn token vận hành (token đồng bộ chỉ sống 30 ngày);
// vẫn bấm Build tay được. Job cập nhật clone và đồng bộ OpenBao trong cùng giao dịch trên host.
// Không nhập token: token đồng bộ nằm trong .secrets/ của host (do `sudo bash scripts/bao-init.sh --setup` tạo), Jenkins chỉ SSH tới host bằng tài khoản flex-ops
// và gọi launcher flex-host-transaction; xem setup/05-init-host-ops.sh. Cần OpenBao đã unseal, nếu sealed thì job lỗi, unseal rồi chạy lại.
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

    triggers {
        pollSCM('H/5 * * * *')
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
                hostOps('openbao-sync')
            }
        }
    }
}

def hostOps(String action) {
    def parts = action.tokenize(' ')
    def shared = load 'shared/host-ops/hostOps.groovy'
    shared.run(parts[0], parts.drop(1))
}
