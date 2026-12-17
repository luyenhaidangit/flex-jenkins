pipeline {
    agent { label 'master' }
    options {
        skipDefaultCheckout()
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 25, unit: 'MINUTES')
        copyArtifactPermission('/database/flex-database-deploy')
    }
    triggers { pollSCM('H/5 * * * *') }
    stages {
        stage('Lấy source đã merge') {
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
                sh 'bash pipelines/database/ci.sh'
                script {
                    env.PUBLISHED = fileExists('release/migrations.tar')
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
    post {
        success {
            script {
                if (env.PUBLISHED == 'true' && env.FLEX_DB_AUTO_DEV == 'true') {
                    build job: 'flex-database-deploy', wait: false, parameters: [
                        string(name: 'CI_BUILD', value: env.BUILD_NUMBER),
                        string(name: 'TARGET', value: 'DEV'),
                        string(name: 'MODE', value: 'UPDATE')
                    ]
                }
            }
        }
    }
}
