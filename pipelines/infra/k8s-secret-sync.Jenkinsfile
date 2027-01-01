// Đồng bộ mật khẩu PostgreSQL từ OpenBao (flex/postgres) vào Secret postgres-secret trong k3s bằng pipelines/infra/k8s-secret-sync.sh, chạy ngay trong container Jenkins.
// Chạy tay (không có trigger): APPLY tắt = chỉ so sánh và báo từng key, APPLY bật = tạo hoặc cập nhật Secret.
// Token đọc OpenBao là file /run/flex-secrets/k8s_sync_vault/vault (reader k8s-sync); kubeconfig của ServiceAccount jenkins-secret-sync là file credential k3s-secret-sync-kubeconfig
// (giá trị từ OpenBao flex/jenkins, khoá k3s_sync_kubeconfig). Job không khởi động lại Pod và không đổi mật khẩu trong database.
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

    stages {
        stage('Checkout') {
            steps {
                deleteDir()
                checkout scm
            }
        }

        stage('Đồng bộ secret postgres') {
            steps {
                withCredentials([file(credentialsId: 'k3s-secret-sync-kubeconfig', variable: 'KUBECONFIG')]) {
                    withEnv(["APPLY=${params.APPLY}", "INCLUDE_FLEX_CORE=${params.INCLUDE_FLEX_CORE}"]) {
                        sh 'bash pipelines/infra/k8s-secret-sync.sh'
                    }
                }
            }
        }
    }
}
