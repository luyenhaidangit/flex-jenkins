pipeline {
    agent { label 'master' }
    environment {
        DB_STATE_REPO = "${env.FLEX_DB_STATE_REPO ?: 'git@github.com:luyenhaidangit/flex-database-state.git'}"
        DB_STATE_BRANCH = "${env.FLEX_DB_STATE_BRANCH ?: 'main'}"
    }
    options {
        skipDefaultCheckout()
        disableConcurrentBuilds()
        timestamps()
        timeout(time: 30, unit: 'MINUTES')
    }
    parameters {
        choice(name: 'ENVIRONMENT', choices: ['dev', 'uat', 'prod'], description: 'Môi trường database đích')
        string(name: 'CI_BUILD', defaultValue: '', description: 'Số build của database/flex-database-ci')
        choice(name: 'MODE', choices: ['PREVIEW', 'UPDATE', 'RECONCILE', 'RESUME'], description: 'Chọn hành động cần thực hiện')
    }
    stages {
        stage('Lấy gói đã kiểm thử') {
            steps {
                deleteDir()
                checkout scm
                script {
                    if (!(params.CI_BUILD ==~ /[1-9][0-9]*/)) {
                        error('CI_BUILD phải là số build CI hợp lệ.')
                    }
                }
                copyArtifacts projectName: '/database/flex-database-ci', selector: specific(params.CI_BUILD),
                    filter: 'release/release.json', fingerprintArtifacts: true
                sh 'bash pipelines/database/prepare-release.sh'
            }
        }
        stage('Xem trước') {
            steps {
                script { runDatabase('PREVIEW') }
                archiveArtifacts artifacts: 'evidence/preview*', fingerprint: true
            }
        }
        stage('Phê duyệt') {
            when { expression { params.MODE in ['RECONCILE', 'RESUME'] } }
            steps {
                input message: "Xác nhận ${params.MODE} trên flex_core (${params.ENVIRONMENT}) với gói CI ${params.CI_BUILD}. Kiểm tra log xem trước và định danh artifact trước khi tiếp tục."
            }
        }
        stage('Áp dụng và xác minh') {
            when { expression { params.MODE != 'PREVIEW' } }
            steps {
                script { runDatabase(params.MODE) }
            }
        }
    }
    post {
        always {
            sh 'mkdir -p evidence'
            writeJSON file: 'evidence/jenkins-build.json', json: [
                result: currentBuild.currentResult, build: env.BUILD_TAG, ciBuild: params.CI_BUILD,
                database: 'flex_core', environment: params.ENVIRONMENT, mode: params.MODE
            ]
            archiveArtifacts artifacts: 'evidence/*', fingerprint: true
        }
    }
}

def runDatabase(String action) {
    withCredentials([sshUserPrivateKey(credentialsId: 'db-state-git-ssh', keyFileVariable: 'DB_STATE_SSH_KEY')]) {
        withEnv(["DEPLOY_ENV=${params.ENVIRONMENT}", "DEPLOY_MODE=${action}", "RELEASE_BUILD=${params.CI_BUILD}"]) {
            sh 'bash pipelines/database/deploy.sh'
        }
    }
}
