pipeline {
    agent { label 'master' }
    environment {
        DB_IMAGE_REPO = "${env.FLEX_DB_IMAGE_REPO ?: 'luyenhaidangit/flex-database'}"
    }
    parameters {
        string(name: 'TRIGGER_REPO', defaultValue: '', description: 'Repo kích hoạt (flex-database, flex-k8s hoặc flex-jenkins)')
        string(name: 'TRIGGER_COMMIT', defaultValue: '', description: 'SHA commit (40 ký tự hex) kích hoạt CI')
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
                script {
                    def allowedRepos = ['flex-database', 'flex-k8s', 'flex-jenkins']
                    if (params.TRIGGER_REPO && !(params.TRIGGER_REPO in allowedRepos)) {
                        error("TRIGGER_REPO không hợp lệ: ${params.TRIGGER_REPO}")
                    }
                    if (params.TRIGGER_COMMIT && !(params.TRIGGER_COMMIT ==~ /[a-f0-9]{40}/)) {
                        error('TRIGGER_COMMIT phải là SHA commit 40 ký tự hex.')
                    }
                    if ((params.TRIGGER_REPO && !params.TRIGGER_COMMIT) || (!params.TRIGGER_REPO && params.TRIGGER_COMMIT)) {
                        error('Phải truyền cả TRIGGER_REPO và TRIGGER_COMMIT, hoặc để trống cả hai.')
                    }
                }
                deleteDir()
                checkout scm
                script {
                    if (params.TRIGGER_REPO == 'flex-jenkins' && params.TRIGGER_COMMIT) {
                        withEnv(["PIN_COMMIT=${params.TRIGGER_COMMIT}"]) {
                            sh 'git checkout --detach "$PIN_COMMIT"'
                        }
                    }
                }
                dir('platform') {
                    git branch: 'main', credentialsId: 'github-ssh', url: 'git@github.com:luyenhaidangit/flex-k8s.git'
                    script {
                        if (params.TRIGGER_REPO == 'flex-k8s' && params.TRIGGER_COMMIT) {
                            withEnv(["PIN_COMMIT=${params.TRIGGER_COMMIT}"]) {
                                sh 'git checkout --detach "$PIN_COMMIT"'
                            }
                        }
                    }
                }
                dir('database') {
                    git branch: 'main', credentialsId: 'github-ssh', url: 'git@github.com:luyenhaidangit/flex-database.git'
                    script {
                        if (params.TRIGGER_REPO == 'flex-database' && params.TRIGGER_COMMIT) {
                            withEnv(["PIN_COMMIT=${params.TRIGGER_COMMIT}"]) {
                                sh 'git checkout --detach "$PIN_COMMIT"'
                            }
                        }
                    }
                }
            }
        }
        stage('Kiểm thử và đóng gói') {
            steps {
                withCredentials([usernamePassword(credentialsId: 'dockerhub-creds', usernameVariable: 'DOCKER_USER', passwordVariable: 'DOCKER_PASS')]) {
                    withEnv([
                        "TRIGGER_REPO=${params.TRIGGER_REPO}",
                        "TRIGGER_COMMIT=${params.TRIGGER_COMMIT}"
                    ]) {
                        sh 'bash pipelines/database/ci.sh'
                    }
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
