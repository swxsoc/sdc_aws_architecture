# Minimal makefile for Sphinx documentation
#

# You can set these variables from the command line, and also
# from the environment for the first two.
SPHINXOPTS    ?=
SPHINXBUILD   ?= sphinx-build
SOURCEDIR     = docs
BUILDDIR      = build

# Terraform helpers
TF_BASE_DIR      ?= base-infrastructure-terraform
TF_PIPELINE_DIR  ?= pipeline-infrastructure-terraform
TF_DEPLOYMENT_DIR ?= deployment-infrastructure-terraform
ENV              ?= dev
MISSION          ?=
TFVARS           ?= $(MISSION).tfvars
WORKSPACE        ?= $(ENV)-$(MISSION)

define require-mission
	@if [ -z "$(MISSION)" ]; then echo "MISSION is required (e.g., make tf-plan-pipeline MISSION=padre)"; exit 1; fi
endef

# Put it first so that "make" without argument is like "make help".
help:
	@$(SPHINXBUILD) -M help "$(SOURCEDIR)" "$(BUILDDIR)" $(SPHINXOPTS) $(O)

.PHONY: help Makefile lambda-test tf-fmt tf-fmt-check tf-validate-base tf-validate-pipeline tf-validate-deployment tf-test-base tf-test-pipeline tf-test-deployment tf-smoke tf-init-base tf-plan-base tf-apply-base tf-workspace tf-init-pipeline tf-plan-pipeline tf-apply-pipeline tf-init-deployment tf-plan-deployment tf-apply-deployment

# Unit tests for the Python Lambdas the pipeline and deployment roots package
lambda-test:
	@python3 -m unittest discover -s "$(TF_PIPELINE_DIR)/lambda/reconciliation" -p 'test_*.py'
	@python3 -m unittest discover -s "$(TF_PIPELINE_DIR)/lambda/alert_notifier" -p 'test_*.py'
	@python3 -m unittest discover -s "$(TF_DEPLOYMENT_DIR)/lambda/status_widget" -p 'test_*.py'

# Terraform targets
tf-fmt:
	terraform fmt -recursive

tf-fmt-check:
	terraform fmt -check -recursive

tf-validate-base:
	@cd "$(TF_BASE_DIR)" && terraform init -backend=false -input=false -lockfile=readonly && terraform validate

tf-validate-pipeline:
	@cd "$(TF_PIPELINE_DIR)" && terraform init -backend=false -input=false -lockfile=readonly && terraform validate

tf-validate-deployment:
	@cd "$(TF_DEPLOYMENT_DIR)" && terraform init -backend=false -input=false -lockfile=readonly && terraform validate

tf-test-base:
	@cd "$(TF_BASE_DIR)" && terraform init -backend=false -input=false -lockfile=readonly && TF_WORKSPACE=default TF_CLI_ARGS_init="-backend=false -input=false" terraform test

tf-test-pipeline:
	@cd "$(TF_PIPELINE_DIR)" && terraform init -backend=false -input=false -lockfile=readonly && TF_WORKSPACE=dev-test TF_CLI_ARGS_init="-backend=false -input=false" terraform test -filter=basic.tftest.hcl && TF_WORKSPACE=prod-test TF_CLI_ARGS_init="-backend=false -input=false" terraform test -filter=production.tftest.hcl && TF_WORKSPACE=dev-demo TF_CLI_ARGS_init="-backend=false -input=false" terraform test -filter=demo.tftest.hcl -var-file=demo.tfvars

tf-test-deployment:
	@cd "$(TF_DEPLOYMENT_DIR)" && terraform init -backend=false -input=false -lockfile=readonly && TF_CLI_ARGS_init="-backend=false -input=false" terraform test

tf-smoke: tf-fmt-check tf-validate-base tf-validate-pipeline tf-validate-deployment tf-test-base tf-test-pipeline tf-test-deployment

tf-init-base:
	@cd "$(TF_BASE_DIR)" && terraform init -input=false -lockfile=readonly

tf-plan-base:
	@cd "$(TF_BASE_DIR)" && terraform plan -input=false

tf-apply-base:
	@cd "$(TF_BASE_DIR)" && terraform apply -input=false

tf-workspace:
	$(call require-mission)
	@cd "$(TF_PIPELINE_DIR)" && terraform workspace select "$(WORKSPACE)"

tf-init-pipeline:
	$(call require-mission)
	@cd "$(TF_PIPELINE_DIR)" && terraform init -reconfigure -input=false -lockfile=readonly
	@cd "$(TF_PIPELINE_DIR)" && terraform workspace select "$(WORKSPACE)"

tf-plan-pipeline: tf-init-pipeline
	$(call require-mission)
	@cd "$(TF_PIPELINE_DIR)" && terraform plan -input=false -var-file="$(TFVARS)"

tf-apply-pipeline: tf-init-pipeline
	$(call require-mission)
	@cd "$(TF_PIPELINE_DIR)" && terraform apply -input=false -var-file="$(TFVARS)"

tf-init-deployment:
	@cd "$(TF_DEPLOYMENT_DIR)" && terraform init -reconfigure -input=false -lockfile=readonly

tf-plan-deployment: tf-init-deployment
	@cd "$(TF_DEPLOYMENT_DIR)" && terraform plan -input=false

tf-apply-deployment: tf-init-deployment
	@cd "$(TF_DEPLOYMENT_DIR)" && terraform apply -input=false

# Catch-all target: route all unknown targets to Sphinx using the new
# "make mode" option.  $(O) is meant as a shortcut for $(SPHINXOPTS).
%: Makefile
	@$(SPHINXBUILD) -M $@ "$(SOURCEDIR)" "$(BUILDDIR)" $(SPHINXOPTS) $(O)
