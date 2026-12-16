pipeline {
    agent { label 'database-pr && !master' }
    options {
        skipDefaultCheckout()
        timestamps()
        timeout(time: 20, unit: 'MINUTES')
    }
    parameters {
        string(name: 'PR_NUMBER', defaultValue: '', description: 'Số pull request trên flex-database')
    }
    stages {
        stage('Nạp pull request') {
            steps {
                deleteDir()
                script {
                    if (!(params.PR_NUMBER ==~ /[1-9][0-9]*/)) { error('PR_NUMBER không hợp lệ.') }
                }
                dir('platform') {
                    git branch: 'main', credentialsId: 'github-ssh', url: 'git@github.com:luyenhaidangit/flex-k8s.git'
                }
                dir('database') {
                    checkout scmGit(
                        branches: [[name: "refs/remotes/origin/pr/${params.PR_NUMBER}"]],
                        userRemoteConfigs: [[url: 'git@github.com:luyenhaidangit/flex-database.git',
                            credentialsId: 'github-ssh',
                            refspec: "+refs/pull/${params.PR_NUMBER}/merge:refs/remotes/origin/pr/${params.PR_NUMBER} +refs/heads/main:refs/remotes/origin/main"]])
                }
            }
        }
        stage('Kiểm tra migration') {
            steps {
                sh '''
                    set -eu
                    image=$(sed -nE 's/^ +image: (postgres:[0-9]+\.[0-9]+-alpine)( +#.*)?$/\1/p' platform/manifests/postgres/deployment.yaml)
                    version=${image#postgres:}
                    version=${version%-alpine}
                    test -n "$version"
                    "${POSTGRES_BIN:-/usr/bin}/pg_ctl" --version | grep -F " $version"
                    cd database
                    npm ci
                    npm test
                    bash scripts/db.sh check flex_core --offline --baseline-ref origin/main
                    npm run test:postgres
                '''
            }
        }
    }
}
