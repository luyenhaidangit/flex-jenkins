pipeline {
    agent { label 'master' }
    environment {
        DB_IMAGE_REPO = "${env.FLEX_DB_IMAGE_REPO ?: 'luyenhaidangit/flex-database'}"
    }
    options {
        skipDefaultCheckout()
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 25, unit: 'MINUTES')
        copyArtifactPermission('/database/flex-database-deploy')
    }
    stages {
        stage('Lấy mã nguồn') {
            steps {
                deleteDir()
                checkout scm
                dir('platform') {
                    git branch: 'main', credentialsId: 'github-ssh', url: 'git@github.com:luyenhaidangit/flex-k8s.git'
                }
                dir('database') {
                    git branch: 'main', credentialsId: 'github-ssh', url: 'git@github.com:luyenhaidangit/flex-database.git'
                }
            }
        }
        stage('Kiểm thử và đóng gói') {
            steps {
                withCredentials([usernamePassword(credentialsId: 'dockerhub-creds', usernameVariable: 'DOCKER_USER', passwordVariable: 'DOCKER_PASS')]) {
                    sh 'bash pipelines/database/ci.sh'
                }
                archiveArtifacts artifacts: 'release/*', allowEmptyArchive: true, fingerprint: true
                sh '''set -eu
                if test -f release/release.json; then
                    mkdir -p "$JENKINS_HOME/flex-database"
                    cp release/release.json "$JENKINS_HOME/flex-database/last-ci.tmp"
                    mv "$JENKINS_HOME/flex-database/last-ci.tmp" "$JENKINS_HOME/flex-database/last-ci.json"
                fi'''
            }
        }
    }
}
