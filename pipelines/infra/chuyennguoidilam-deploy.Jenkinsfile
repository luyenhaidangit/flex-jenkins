// Build và triển khai web chuyennguoidilam (2 service cùng REPO_REF) bằng cách gọi lần lượt infra/compose-deploy ở chế độ BUILD_ON_SERVER.
// agent none: không giữ executor trong lúc chờ job con, tránh khoá chết khi node master chỉ có 1 executor.
pipeline {
    agent none

    options {
        disableConcurrentBuilds()
        timestamps()
        buildDiscarder(logRotator(numToKeepStr: '30'))
        timeout(time: 60, unit: 'MINUTES')
    }

    stages {
        stage('chuyennguoidilam') {
            steps {
                build job: 'infra/compose-deploy', parameters: [
                    string(name: 'SERVICE', value: 'chuyennguoidilam'),
                    string(name: 'DEPLOY_MODE', value: 'BUILD_ON_SERVER'),
                ]
            }
        }

        stage('chuyennguoidilam-root') {
            steps {
                build job: 'infra/compose-deploy', parameters: [
                    string(name: 'SERVICE', value: 'chuyennguoidilam-root'),
                    string(name: 'DEPLOY_MODE', value: 'BUILD_ON_SERVER'),
                ]
            }
        }
    }
}
