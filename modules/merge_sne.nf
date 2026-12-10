// merge_sne.nf

process MERGE_SNE {

	label 'SN_nf_combine_sne'

	input:
	val SPEC_BIN               // Path to Spectronaut binary
	val LICENSE                // License key
	path sne_files
	val PROP_DIA
	val REPORT_FLAGS
	val COND_SETUP
	path input_norm_sne, stageAs: 'input_norm/*'
	path sample_linking, stageAs: 'sample_linking/*'
	val output_dir

	script:
	def inputNormFlag     = input_norm_sne ? "--inputNormalizationSNE \"${input_norm_sne}\"" : ""
	def sampleLinkingFlag = sample_linking ? "--sampleLinking \"${sample_linking}\"" : ""
	"""
	set -euxo pipefail

	echo "Nextflow working directory: \$PWD"
	echo "Input SNE files: ${sne_files}"

	mkdir -p sne_staging "${output_dir}"

	echo "Checking input SNE files:"
	ls -lh ${sne_files}

	echo "Copying SNE files to staging directory..."
	cp -v ${sne_files} sne_staging/

	dotnet ${SPEC_BIN} activate ${LICENSE}

	dotnet ${SPEC_BIN} manageSNE --merge -setTemp "${params.tmp_dir}" \
	-d sne_staging \
	-o "${output_dir}" \
	-n "${params.JOB_NAME}" \
	${params.PROP_SEARCH ?: ''} \
	${COND_SETUP ? "-con \"${COND_SETUP}\"" : ""} \
	${REPORT_FLAGS ?: ""} \
	${PROP_DIA ? "-s \"${PROP_DIA}\"" : ""} \
	${inputNormFlag} \
	${sampleLinkingFlag}
	"""
}

process MANAGE_SNE_PROCESS {

	label 'SN_nf_combine_sne'

	input:
	val SPEC_BIN               // Path to Spectronaut binary
	val LICENSE                // License key
	path sne_file
	val PROP_DIA
	path rs_files
	val COND_SETUP
	path input_norm_sne, stageAs: 'input_norm/*'
	path sample_linking, stageAs: 'sample_linking/*'
	val output_dir

	script:
	def reportFlags = rs_files
		? (rs_files instanceof List ? rs_files : [rs_files]).collect { "-rs \"${it}\"" }.join(' ')
		: ""
	def inputNormFlag     = input_norm_sne ? "--inputNormalizationSNE \"${input_norm_sne}\"" : ""
	def sampleLinkingFlag = sample_linking ? "--sampleLinking \"${sample_linking}\"" : ""
	"""
	set -euxo pipefail

	echo "Nextflow working directory: \$PWD"
	echo "Input SNE file: ${sne_file}"
	echo "Report schema(s): ${rs_files}"

	mkdir -p "${output_dir}"

	dotnet ${SPEC_BIN} activate ${LICENSE}

	dotnet ${SPEC_BIN} manageSNE --merge -setTemp "${params.tmp_dir}" \
	-f "${sne_file}" \
	-o "${output_dir}" \
	-n "${params.JOB_NAME}" \
	${params.PROP_SEARCH ?: ''} \
	${COND_SETUP ? "-con \"${COND_SETUP}\"" : ""} \
	${reportFlags} \
	${PROP_DIA ? "-s \"${PROP_DIA}\"" : ""} \
	${inputNormFlag} \
	${sampleLinkingFlag}
	"""
}

process EXPORT_REPORT {

	label 'SN_nf_combine_sne'

	input:
	val SPEC_BIN               // Path to Spectronaut binary
	val LICENSE                // License key
	path sne_file
	path rs_files
	val output_dir

	script:
	def reportFlags = (rs_files instanceof List ? rs_files : [rs_files])
		.collect { "-rs \"${it}\"" }
		.join(' ')
	"""
	set -euxo pipefail

	echo "Nextflow working directory: \$PWD"
	echo "Input SNE file: ${sne_file}"
	echo "Report schema(s): ${rs_files}"

	mkdir -p "${output_dir}"

	dotnet ${SPEC_BIN} activate ${LICENSE}

	dotnet ${SPEC_BIN} manageSNE -setTemp "${params.tmp_dir}" \
	-f "${sne_file}" \
	-o "${output_dir}" \
	-n "${params.JOB_NAME}" \
	${reportFlags}
	"""
}
