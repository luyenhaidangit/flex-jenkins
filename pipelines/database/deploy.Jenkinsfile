def approvedBy = ''
def artifactVersion = ''

pipeline {
    agent { label 'master' }
    environment {
        DB_STATE_REPO = "${env.FLEX_DB_STATE_REPO ?: 'git@github.com:luyenhaidangit/flex-database-state.git'}"
        DB_STATE_BRANCH = "${env.FLEX_DB_STATE_BRANCH ?: 'main'}"
        DB_SOURCE_REPO = 'git@github.com:luyenhaidangit/flex-database.git'
    }
    options {
        skipDefaultCheckout()
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 45, unit: 'MINUTES')
    }
    // Tham số chỉ khai báo trong job-dsl/database.groovy; khối parameters ở đây sẽ ghi đè dropdown.
    stages {
        stage('Lấy gói đã kiểm thử') {
            steps {
                deleteDir()
                checkout scm
                script {
                    artifactVersion = params.PINNED_VERSION?.trim() ?: params.ARTIFACT_VERSION?.trim() ?: ''
                    currentBuild.displayName = "#${env.BUILD_NUMBER} ${params.ENVIRONMENT} ${artifactVersion}"
                    withCredentials([sshUserPrivateKey(credentialsId: 'db-state-git-ssh', keyFileVariable: 'DB_STATE_SSH_KEY')]) {
                        withEnv(["ARTIFACT_VERSION=${artifactVersion}"]) {
                            sh 'bash pipelines/database/prepare-release.sh'
                        }
                    }
                }
            }
        }
        stage('Xem trước') {
            steps {
                script { runDatabase('PREVIEW', '', artifactVersion) }
                archiveArtifacts artifacts: 'evidence/preview*', fingerprint: true
            }
        }
        stage('Phê duyệt') {
            when { expression { params.MODE in ['RECONCILE', 'RESUME'] || (params.MODE == 'UPDATE' && params.ENVIRONMENT != 'dev') } }
            steps {
                timeout(time: 15, unit: 'MINUTES') {
                    script {
                        approvedBy = input(
                            message: "Xác nhận ${params.MODE} trên flex_core (${params.ENVIRONMENT}) với bản ${artifactVersion}. Kiểm tra log xem trước: đích, phiên bản và danh sách changeset.",
                            submitterParameter: 'APPROVED_BY'
                        )
                    }
                }
            }
        }
        stage('Áp dụng và xác minh') {
            when { expression { params.MODE != 'PREVIEW' } }
            steps {
                script { runDatabase(params.MODE, approvedBy, artifactVersion) }
            }
        }
    }
    post {
        always {
            sh 'mkdir -p evidence'
            writeJSON file: 'evidence/jenkins-build.json', json: [
                result: currentBuild.currentResult, build: env.BUILD_TAG, artifactVersion: artifactVersion,
                database: 'flex_core', environment: params.ENVIRONMENT, mode: params.MODE
            ]
            archiveArtifacts artifacts: 'evidence/*', fingerprint: true
        }
    }
}

def runDatabase(String action, String approver, String version) {
    def requester = currentBuild.getBuildCauses('hudson.model.Cause$UserIdCause')
    withCredentials([
        sshUserPrivateKey(credentialsId: 'db-state-git-ssh', keyFileVariable: 'DB_STATE_SSH_KEY'),
        sshUserPrivateKey(credentialsId: 'github-ssh', keyFileVariable: 'DB_SOURCE_SSH_KEY')
    ]) {
        withEnv([
            "DEPLOY_ENV=${params.ENVIRONMENT}", "DEPLOY_MODE=${action}", "ARTIFACT_VERSION=${version}",
            "BACKUP=${params.BACKUP}", "APPROVED_BY=${approver}",
            "REQUESTED_BY=${requester ? requester[0].userId : 'tự động'}"
        ]) {
            sh 'bash pipelines/database/deploy.sh'
        }
    }
}
