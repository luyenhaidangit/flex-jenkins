pipeline {
    agent { label 'master' }
    options {
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 5, unit: 'MINUTES')
    }
    environment { JENKINS_URL = 'https://jenkins.luyenhaidangit.pro' }
    stages {
        stage('Đồng bộ webhook') {
            steps {
                withCredentials([usernamePassword(credentialsId: 'github-token', usernameVariable: 'GITHUB_USER', passwordVariable: 'GH_TOKEN')]) {
                    sh 'bash pipelines/database/sync-webhooks.sh --apply'
                }
            }
        }
        stage('Khởi tạo CI') {
            when { expression { currentBuild.previousSuccessfulBuild == null } }
            steps {
                build job: 'flex-database-ci', wait: false
            }
        }
    }
}
