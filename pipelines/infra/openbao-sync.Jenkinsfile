// Đồng bộ khoá trong mounts/openbao/secrets.list (repo flex-environment) vào OpenBao, tạo token reader và gia hạn token vận hành bằng
// pipelines/infra/openbao-sync.sh, chạy ngay trong container Jenkins: không SSH và không chạy gì trên host.
// GitHub Actions của flex-environment (openbao-sync.yml) gọi ngay khi push mounts/openbao/*.list lên main; ngoài ra chạy mỗi 12 giờ một lần để gia hạn token vận hành (token đồng bộ chỉ sống 30 ngày);
// vẫn bấm Build tay được. Không nhập token: token đồng bộ nằm trong .secrets/ của flex-environment (do `bao-init.sh --setup` tạo), mount vào Jenkins tại /run/flex-secrets.
// Kubeconfig là file credential k3s-secret-sync-kubeconfig (ServiceAccount jenkins-secret-sync). Cần OpenBao đã unseal, nếu sealed thì job lỗi, unseal rồi chạy lại.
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
        cron('H H/12 * * *')
    }

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
                dir('env') {
                    git url: 'git@github.com:luyenhaidangit/flex-environment.git', branch: 'main', credentialsId: 'github-ssh'
                }
            }
        }

        stage('Đồng bộ OpenBao') {
            steps {
                withCredentials([file(credentialsId: 'k3s-secret-sync-kubeconfig', variable: 'KUBECONFIG')]) {
                    sh 'bash pipelines/infra/openbao-sync.sh'
                }
            }
        }
    }
}
