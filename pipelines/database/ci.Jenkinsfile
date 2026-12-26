pipeline {
    agent { label 'master' }
    environment {
        DB_IMAGE_REPO = "${env.FLEX_DB_IMAGE_REPO ?: 'luyenhaidangit/flex-database'}"
        DB_STATE_REPO = "${env.FLEX_DB_STATE_REPO ?: 'git@github.com:luyenhaidangit/flex-database-state.git'}"
        DB_STATE_BRANCH = "${env.FLEX_DB_STATE_BRANCH ?: 'main'}"
    }
    parameters {
        string(name: 'TRIGGER_REPO', defaultValue: '', description: 'Repo kích hoạt (flex-database, flex-k8s hoặc flex-jenkins)')
        string(name: 'TRIGGER_COMMIT', defaultValue: '', description: 'SHA commit (40 ký tự hex) kích hoạt CI')
        string(name: 'DB_BASELINE_REFS', defaultValue: '', description: 'Mốc bổ sung (SHA, cách nhau bằng dấu phẩy); chỉ cần khi chưa có mốc phát hành')
    }
    options {
        skipDefaultCheckout()
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 25, unit: 'MINUTES')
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
                withCredentials([
                    usernamePassword(credentialsId: 'dockerhub-creds', usernameVariable: 'DOCKER_USER', passwordVariable: 'DOCKER_PASS'),
                    sshUserPrivateKey(credentialsId: 'db-state-git-ssh', keyFileVariable: 'DB_STATE_SSH_KEY')
                ]) {
                    withEnv([
                        "TRIGGER_REPO=${params.TRIGGER_REPO}",
                        "TRIGGER_COMMIT=${params.TRIGGER_COMMIT}",
                        "DB_BASELINE_REFS=${params.DB_BASELINE_REFS}"
                    ]) {
                        sh 'bash pipelines/database/ci.sh'
                    }
                }
                archiveArtifacts artifacts: 'release/*', allowEmptyArchive: true, fingerprint: true
                script {
                    if (fileExists('release/release.json')) {
                        currentBuild.displayName = "#${env.BUILD_NUMBER} ${readJSON(file: 'release/release.json').artifactVersion}"
                    }
                }
            }
        }
        stage('Triển khai dev') {
            when { expression { fileExists('release/artifact-version.txt') } }
            steps {
                script {
                    // Commit cũ hơn đỉnh main (chạy lại, kích hoạt muộn) không được đè lên dev.
                    def isTip = dir('database') {
                        sh(returnStatus: true, script: 'test "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)"') == 0
                    }
                    if (!isTip) {
                        echo 'Commit database không phải đỉnh main; không tự triển khai.'
                        return
                    }
                    build job: '/database/flex-database-deploy', wait: false, parameters: [
                        string(name: 'ENVIRONMENT', value: 'dev'),
                        string(name: 'MODE', value: 'UPDATE'),
                        string(name: 'PINNED_VERSION', value: readFile('release/artifact-version.txt').trim()),
                        booleanParam(name: 'BACKUP', value: false)
                    ]
                }
            }
        }
    }
}
