#!/bin/bash

set -e

test -z "${MODULE_NAME}" && MODULE_NAME=$INPUT_MODULE_NAME
test -z "${MODULE_SOURCE}" && MODULE_SOURCE=$INPUT_MODULE_SOURCE
test -z "${COMPOSER_NAME}" && COMPOSER_NAME=$INPUT_COMPOSER_NAME
test -z "${MAGENTO_VERSION}" && MAGENTO_VERSION=$INPUT_MAGENTO_VERSION
test -z "${PROJECT_NAME}" && PROJECT_NAME=$INPUT_PROJECT_NAME
test -z "${ELASTICSEARCH}" && ELASTICSEARCH=$INPUT_ELASTICSEARCH
test -z "${PHPUNIT_FILE}" && PHPUNIT_FILE=$INPUT_PHPUNIT_FILE
test -z "${REPOSITORY_URL}" && REPOSITORY_URL=$INPUT_REPOSITORY_URL
test -z "${BLOCK_INSECURE}" && BLOCK_INSECURE=$INPUT_BLOCK_INSECURE

# Maintain backwards-compatibility with old 'ce_version' input.
test -z "${MAGENTO_VERSION}" && MAGENTO_VERSION=$INPUT_CE_VERSION
test -z "${MAGENTO_VERSION}" && MAGENTO_VERSION=$CE_VERSION

test -z "$MAGENTO_VERSION" && MAGENTO_VERSION="2.4.3-p1"
test -z "$PROJECT_NAME" && PROJECT_NAME="magento/project-community-edition"
test -z "${REPOSITORY_URL}" && REPOSITORY_URL="https://repo-magento-mirror.fooman.co.nz/"
test -z "$DISABLE_DATABASE_DUMP" && DISABLE_DATABASE_DUMP="1"
test -z "${BLOCK_INSECURE}" && BLOCK_INSECURE="true"

if [[ "$MAGENTO_VERSION" == "2.4."* ]]; then
    ELASTICSEARCH=1
fi

test -z "${MODULE_NAME}" && (echo "'module_name' is not set")
test -z "${COMPOSER_NAME}" && (echo "'composer_name' is not set" && exit 1)

#MAGENTO_ROOT=/tmp/m2
MAGENTO_ROOT=/var/www/magento2ce
PROJECT_PATH=$GITHUB_WORKSPACE

echo "Using Magento root ${MAGENTO_ROOT}"

echo "Pre Project Script [pre_project_script]: $INPUT_PRE_PROJECT_SCRIPT"
if [[ ! -z "$INPUT_PRE_PROJECT_SCRIPT" && -f "${GITHUB_WORKSPACE}/$INPUT_PRE_PROJECT_SCRIPT" ]] ; then
    echo "Running custom pre_project_script: ${INPUT_PRE_PROJECT_SCRIPT}"
    . ${GITHUB_WORKSPACE}/$INPUT_PRE_PROJECT_SCRIPT
fi

echo "MySQL checks"
nc -z -w1 mysql 3306 || (echo "MySQL is not running" && exit)
php /docker-files/db-create-and-test.php magento2 || exit
php /docker-files/db-create-and-test.php magento2test || exit

echo "Setup Magento credentials"
test -z "${MAGENTO_MARKETPLACE_USERNAME}" || composer global config http-basic.repo.magento.com $MAGENTO_MARKETPLACE_USERNAME $MAGENTO_MARKETPLACE_PASSWORD

echo "Prepare composer installation for $MAGENTO_VERSION"
composer create-project --repository=$REPOSITORY_URL --no-install --no-progress --no-plugins $PROJECT_NAME $MAGENTO_ROOT "$MAGENTO_VERSION"

echo "Setup extension source folder within Magento root"
cd $MAGENTO_ROOT
mkdir -p local-source/
cd local-source/
cp -R ${GITHUB_WORKSPACE}/${MODULE_SOURCE} $GITHUB_ACTION
cd $MAGENTO_ROOT

echo "Post Project Script [post_project_script]: $INPUT_POST_PROJECT_SCRIPT"
if [[ ! -z "$INPUT_POST_PROJECT_SCRIPT" && -f "${GITHUB_WORKSPACE}/$INPUT_POST_PROJECT_SCRIPT" ]] ; then
    echo "Running custom post_project_script: ${INPUT_POST_PROJECT_SCRIPT}"
    . ${GITHUB_WORKSPACE}/$INPUT_POST_PROJECT_SCRIPT
fi

echo "Configure extension source in composer"
# https://github.com/composer/composer/issues/12623#issuecomment-3551953185
composer config --unset repositories || true
composer config --unset repo.0
composer config repositories.local-source path local-source/\*
composer config repositories.magento composer $REPOSITORY_URL
composer require $COMPOSER_NAME:@dev --no-update --no-interaction

echo "Pre Install Script [magento_pre_install_script]: $INPUT_MAGENTO_PRE_INSTALL_SCRIPT"
if [[ ! -z "$INPUT_MAGENTO_PRE_INSTALL_SCRIPT" && -f "${GITHUB_WORKSPACE}/$INPUT_MAGENTO_PRE_INSTALL_SCRIPT" ]] ; then
    echo "Running custom magento_pre_install_script: ${INPUT_MAGENTO_PRE_INSTALL_SCRIPT}"
    . ${GITHUB_WORKSPACE}/$INPUT_MAGENTO_PRE_INSTALL_SCRIPT
fi

echo "Allow composer plugins"
composer config --no-plugins allow-plugins true

if [[ "$MAGENTO_VERSION" == "2.4.4" ]]; then
    echo "Quick fix for Magento 2.4.4"
    composer require monolog/monolog:2.6.0 --no-update
fi

echo "Configure Composer audit.block-insecure"
composer config audit.block-insecure "$BLOCK_INSECURE"

echo "Ignore known security advisories"
composer config --json audit.ignore '{"PKSA-t85t-2sdq-9qvz": "Ignored for CI", "PKSA-z3gr-8qht-p93v": "Ignored for CI", "PKSA-rkkf-636k-qjb3": "Ignored for CI", "PKSA-wws7-mr54-jsny": "Ignored for CI", "PKSA-db8d-773v-rd1n": "Ignored for CI", "PKSA-qv5y-crcz-9nxw": "Ignored for CI", "PKSA-kbc7-dq62-pt7d": "Ignored for CI", "PKSA-w9tt-7782-78jx": "Ignored for CI", "PKSA-nw7t-jkd4-nbqj": "Ignored for CI", "PKSA-v91r-5yvq-6fb3": "Ignored for CI", "PKSA-f9j7-4qg7-xnh7": "Ignored for CI", "PKSA-b567-hr8h-6y87": "Ignored for CI", "PKSA-xn7j-m1zk-v6f1": "Ignored for CI", "PKSA-yzqp-9p72-qzk2": "Ignored for CI"}'

echo "Run installation"
COMPOSER_MEMORY_LIMIT=-1 composer install --no-interaction --no-progress

if [[ "$MAGENTO_VERSION" == "2.4.0" ]]; then
  #Dotdigital tests don't work out of the box
  rm -rf "$MAGENTO_ROOT/vendor/dotmailer/dotmailer-magento2-extension/Test/Integration/"
fi

echo "Gathering specific Magento setup options"
SETUP_ARGS="--base-url=http://magento2.test/ \
--db-host=mysql --db-name=magento2 \
--db-user=root --db-password=root \
--admin-firstname=John --admin-lastname=Doe \
--admin-email=johndoe@example.com \
--admin-user=johndoe --admin-password=johndoe!1234 \
--backend-frontname=admin --language=en_US \
--currency=USD --timezone=Europe/Amsterdam \
--sales-order-increment-prefix=ORD_ --session-save=db \
--use-rewrites=1"

SEARCH_ENGINE_VERSION="elasticsearch7"
if [[ "$MAGENTO_VERSION" == 2.4.8* || "$MAGENTO_VERSION" == 2.4.9* ]]; then
  SEARCH_ENGINE_VERSION="elasticsearch8"
fi

# only add the --search-engine param if it is supported
if bin/magento setup:install --help | grep -q '\-\-search\-engine='; then
    SETUP_ARGS="$SETUP_ARGS --search-engine=$SEARCH_ENGINE_VERSION"
fi

if [[ "$ELASTICSEARCH" == "1" ]]; then
    SETUP_ARGS="$SETUP_ARGS --elasticsearch-host=es --elasticsearch-port=9200 --elasticsearch-enable-auth=0 --elasticsearch-timeout=60"
fi

echo "Run Magento setup: $SETUP_ARGS"
php bin/magento setup:install $SETUP_ARGS

echo "Post Install Script [magento_post_install_script]: $INPUT_MAGENTO_POST_INSTALL_SCRIPT"
if [[ ! -z "$INPUT_MAGENTO_POST_INSTALL_SCRIPT" && -f "${GITHUB_WORKSPACE}/$INPUT_MAGENTO_POST_INSTALL_SCRIPT" ]] ; then
    echo "Running custom magento_post_install_script: ${INPUT_MAGENTO_POST_INSTALL_SCRIPT}"
    . ${GITHUB_WORKSPACE}/$INPUT_MAGENTO_POST_INSTALL_SCRIPT
fi

if [[ "$DISABLE_DATABASE_DUMP" == "1" ]]; then
  echo "Disabling phpunit.xml database dump"
  sed -i 's/protected \$dumpDb = true;/protected \$dumpDb = false;/' "$MAGENTO_ROOT/dev/tests/integration/framework/Magento/TestFramework/Application.php"
fi

echo "Trying phpunit.xml file $PHPUNIT_FILE"
if [[ ! -z "$PHPUNIT_FILE" ]] ; then
    PHPUNIT_FILE=${GITHUB_WORKSPACE}/${PHPUNIT_FILE}
fi

if [[ ! -f "$PHPUNIT_FILE" ]] ; then
    if [[ "$MAGENTO_VERSION" == 2.4.8* || "$MAGENTO_VERSION" == 2.4.9* ]]; then
      PHPUNIT_FILE=/docker-files/phpunitv10.xml
    else
      PHPUNIT_FILE=/docker-files/phpunit.xml
    fi
fi
echo "Using PHPUnit file: $PHPUNIT_FILE"

echo "Prepare for integration tests"
cd $MAGENTO_ROOT
cp /docker-files/install-config-mysql.php dev/tests/integration/etc/install-config-mysql.php
if [[ "$ELASTICSEARCH" == "1" ]]; then
    sed -e "s/{{SEARCH_ENGINE_VERSION}}/$SEARCH_ENGINE_VERSION/" < /docker-files/install-config-mysql-with-es.php > dev/tests/integration/etc/install-config-mysql.php
fi

sed "s#%COMPOSER_NAME%#$COMPOSER_NAME#g" $PHPUNIT_FILE > dev/tests/integration/phpunit.xml

for TESTSFOLDER in $(xmlstarlet select -t -v '/phpunit/testsuites/testsuite/directory/text()' dev/tests/integration/phpunit.xml)
do
   if [[ ! -d "$MAGENTO_ROOT/dev/tests/integration/$TESTSFOLDER" ]]
   then
       echo "Optional $TESTSFOLDER location does not exist on your filesystem - removing it from phpunit.xml"
       xmlstarlet ed --inplace -d "//phpunit/testsuites/testsuite/directory[contains(text(),'$TESTSFOLDER')]" dev/tests/integration/phpunit.xml
   fi
done

php -r "echo ini_get('memory_limit').PHP_EOL;"

echo "Run the integration tests"
cd $MAGENTO_ROOT/dev/tests/integration && ../../../vendor/bin/phpunit -c phpunit.xml
