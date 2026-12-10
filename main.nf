#!/usr/bin/env nextflow

include { PULSAR_1_LIB } from './modules/SN_pulsarStages.nf'
include { PULSAR_1_LIB_BATCH } from './modules/SN_pulsarStages.nf'
include { GENERATE_QSP } from './modules/SN_pulsarStages.nf'
include { PULSAR_3_LIB } from './modules/SN_pulsarStages.nf'
include { PULSAR_3_LIB_BATCH } from './modules/SN_pulsarStages.nf'

include { COMBINE_PSAR	} from './modules/combine_psar.nf'
include { WORKFLOW_DIA	} from './modules/SN_dia.nf'
include { WORKFLOW_DIA_BATCH } from './modules/SN_dia.nf'
include { COMBINE_SNE_REPORT	} from './modules/combine_sne.nf'
include { COMBINE_SNE	} from './modules/combine_sne.nf'
include { MERGE_SNE	} from './modules/merge_sne.nf'
include { MANAGE_SNE_PROCESS } from './modules/merge_sne.nf'
include { EXPORT_REPORT } from './modules/merge_sne.nf'
include { SAMPLING_RAWFILES  } from './modules/rawfile_sampling.nf'

// --- Normalize file-based params ---
def resolveFilePath(val) {
	if (!val) return null
	def f = file(val)
	return f.exists() ? f.toAbsolutePath().toString() : file("${launchDir}/${val}").toAbsolutePath().toString()
}

// --- Shared Spectronaut setup helpers ---
def resolveSpecBin() {
	def usingContainer = !workflow.profile.split(',').contains('host')

	if (usingContainer && !params.image_path) {
		error "ERROR: container execution (default / '-profile container') requires 'image_path' to be set. Use '-profile host' with 'spec_bin' for native execution."
	}

	if (!usingContainer && !params.spec_bin) {
		error "ERROR: '-profile host' requires 'spec_bin' to be set."
	}

	def spec_bin = usingContainer
		? (params.spec_bin ?: '/usr/lib/spectronaut/SpectronautCMD.dll')
		: resolveFilePath(params.spec_bin)

	println "Spectronaut executable: ${spec_bin}"
	return spec_bin
}

def resolveLicense() {
	def license = params.license?.toString()?.trim()

	if (!license) {
		error "License must be provided in params.yaml"
	}

	if (new File(license).exists()) {
		def licenseFile = new File(license)

		if (!licenseFile.isFile()) {
			error "License path exists but is not a file: ${license}"
		}

		license = licenseFile.readLines()[0]?.trim()

		if (!license) {
			error "License file is empty: ${licenseFile}"
		}

		println "License loaded from file: ${licenseFile}"
	} else {
		println "License provided directly as a value"
	}

	return license
}

def discoverReportFiles() {
	def rsDirPath = resolveFilePath(params.rs_dir ?: "${launchDir}/rs")
	def rsDir = new File(rsDirPath)
	def reportFiles = rsDir.isDirectory()
		? (rsDir.listFiles()
			?.findAll { it.isFile() && it.name.endsWith('.rs') }
			?.sort { it.name }
			?.collect { it.absolutePath } ?: [])
		: []

	if (params.containsKey('REPORT') && params.REPORT && !params.REPORT.toString().contains("null")) {
		log.warn "params.REPORT is no longer used; place .rs report schema files in '${rsDirPath}' instead."
	}

	return [dir: rsDirPath, files: reportFiles]
}

def resolveOptionalPathInput(paramVal, paramName) {
	if (!paramVal || paramVal.toString().contains("null")) {
		return []
	}
	def resolved = resolveFilePath(paramVal.toString().trim())
	if (!file(resolved).exists()) {
		error "ERROR: ${paramName} file does not exist: ${resolved}"
	}
	return file(resolved)
}

def resolveSneFile() {
	if (params.sne) {
		def snePath = resolveFilePath(params.sne)
		if (!new File(snePath).isFile()) {
			error "ERROR: Specified --sne path does not exist or is not a file: ${snePath}"
		}
		return snePath
	}

	def diaOutDir = new File(params.dia_output.toString())
	def foundSnes = []
	if (diaOutDir.isDirectory()) {
		diaOutDir.eachFileRecurse { f ->
			if (f.isFile() && f.name.endsWith('.sne')) {
				foundSnes << f.absolutePath
			}
		}
	}
	if (foundSnes.size() == 1) {
		log.info "Auto-detected SNE file: ${foundSnes[0]}"
		return foundSnes[0]
	} else if (foundSnes.isEmpty()) {
		error "ERROR: No --sne file specified and no .sne files found in ${params.dia_output}."
	} else {
		error "ERROR: Multiple .sne files found in ${params.dia_output}. Please specify one with --sne <path/to/file.sne>:\n  ${foundSnes.join('\n  ')}"
	}
}

workflow {

	def spec_bin = resolveSpecBin()

	// Create the log directory
	def logDir = new File(params.log_dir)
	if (!logDir.exists() && !logDir.mkdirs()) {
		error "Could not create log directory: ${params.log_dir}"
	}

	//check if intermediates directory exists
	def intermediates = new File("${params.intermediates_output}")
	if (!intermediates.exists()) {
		intermediates.mkdirs()
	}

	//checking if output dir exists
	def out_dir = new File("${params.lib_output}")
	if (!out_dir.exists()) {
		out_dir.mkdirs()
	}

	//checking if DIA output dir exists
	def dia_out = new File("${params.dia_output}")
	if (!dia_out.exists()) {
		dia_out.mkdirs()
	}

	//checking if temporary dir exists
	def tmp_dir = new File("${params.tmp_dir}")
	if (!tmp_dir.exists()) {
		tmp_dir.mkdirs()
	}

	def license = resolveLicense()

	def FASTA   = resolveFilePath(params.FASTA)
	RANDOM_SLEEP = Channel.value(file("${baseDir}/scripts/random_sleep.sh"))

	// Optional (normalize only if user defined something other than null)
	def EXT_PSAR    = (params.EXT_PSAR && !params.EXT_PSAR.contains("null")) ? resolveFilePath(params.EXT_PSAR) : ""
	def PROP_DIA    = (params.PROP_DIA && !params.PROP_DIA.contains("null")) ? resolveFilePath(params.PROP_DIA) : ""
	def COND_SETUP  = (params.COND_SETUP && !params.COND_SETUP.contains("null")) ? resolveFilePath(params.COND_SETUP) : ""

	// Discover all *.rs report schema files inside the rs/ directory (default: ${launchDir}/rs)
	def rsInfo = discoverReportFiles()
	def reportFiles = rsInfo.files
	if (reportFiles) {
		log.info "Using report schema(s) from ${rsInfo.dir}: ${reportFiles}"
	} else {
		log.info "No .rs report schema files found in ${rsInfo.dir}; using default Spectronaut report settings."
	}
	def REPORT_FLAGS = reportFiles.collect { "-rs \"${it}\"" }.join(' ')

	log.info "Pipeline Name: ${workflow.manifest.name}"
	log.info "Author: ${workflow.manifest.author}"
	log.info "Description: ${workflow.manifest.description}"
	log.info "HomePage: ${workflow.manifest.homePage}"
	log.info "Main Script: ${workflow.manifest.mainScript}"
	log.info "Nextflow Version Required: ${workflow.manifest.nextflowVersion}"
	log.info "Pipeline Version: ${workflow.manifest.version}"
	
	if (params.sample_size) {
		log.info "INFO: Executing random sampling"
		sampled_tsv = SAMPLING_RAWFILES(
			params.rawfile_dir,
			params.sample_size,
			0,
			file("${baseDir}/scripts/sampling_rawfiles.py")
		)
		
		// When the TSV file is emitted, read and process it
		rawfiles_for_lib = sampled_tsv
				.map { it.toString() }
				.map { tsv_path ->
					println "[DEBUG] TSV path received: $tsv_path"
					return file(tsv_path).text
						.readLines()
						.collect { it.trim() }
						.findAll { it }
						.collect { rawfile_path ->
							file(rawfile_path)
						}
				}
				.flatten()
				.ifEmpty { error "TSV file exists but has no usable paths." }
		
		// Print the loaded paths
		rawfiles_for_lib.subscribe { println "Rawfile: $it" }
		
		// Count and print how many rawfiles were loaded
		rawfiles_for_lib.count().subscribe { println "Loaded $it raw files for processing" }
		
	} else {
		// Load .d and other rawfiles from the directory
		rawfiles_for_lib = Channel.fromPath("${params.rawfile_dir}/*.{d,raw,RAW,wiff,mzML}", type: 'any', checkIfExists: true, glob: true)
					.ifEmpty { error "No Bruker/raw/wiff/mzML files found in ${params.rawfile_dir}" }
					.map { it.toAbsolutePath().toString() }
	
		rawfiles_for_lib.count().subscribe { println "Found $it raw files in ${params.rawfile_dir}" }
	}

	// Static parameter channels
	Spectronaut = Channel.value(spec_bin)
	SN_license = Channel.value(license)
	
	// Process each raw file in parallel
	
	def batchSize = params.batch_size ? params.batch_size.toInteger() : 1
	
	println "Batch size: ${batchSize}"

	if (batchSize > 1) {
		rawfiles_for_lib
		.buffer(size: batchSize, remainder: true) // Group into batches of user-defined size
		.ifEmpty { error "No batches were produced. Check the rawfile count." }
		.set { rawfile_batches }
		log.info "Processing raw files in batches of ${params.batch_size} for PulsarStep1"
		rawfile_batches.subscribe { println "Processing batch: $it" }
		pulsarStep1_output = PULSAR_1_LIB_BATCH(Spectronaut, SN_license, FASTA, rawfile_batches, PROP_DIA ?: "", "pulsarStep1")
		rawf_mapped_psar = pulsarStep1_output.map{ rawfile, psar -> psar }

	} else {
		rawfiles_for_lib
		.set { rawfile_mapped }
		log.info "Processing raw files individually (batch size = 1) for PulsarStep1"
		rawfile_mapped.subscribe { println "Processing Mapped rawfile: $it" }
		pulsarStep1_output = PULSAR_1_LIB(Spectronaut, SN_license, FASTA, rawfile_mapped, PROP_DIA ?: "", "pulsarStep1")
		rawf_mapped_psar = pulsarStep1_output.map{ rawfile, psar -> psar }
	}

	rawfile_dir = Channel.value(params.rawfile_dir)
	sample_size = Channel.value(params.sample_size)
	
	qsp_file = GENERATE_QSP(Spectronaut, SN_license, FASTA, rawf_mapped_psar.collect(), PROP_DIA ?: "", "pulsarStep2")

	qsp_file.view { "QSP OUTPUT: $it" }

	pulsar3_input = pulsarStep1_output.combine(qsp_file).map { item -> tuple(item[0], item[1], item[2])}

	pulsar3_input.view { "PULSAR STEP3 INPUT: $it" }

	if (batchSize > 1) {
		pulsarStep3_output = PULSAR_3_LIB_BATCH(Spectronaut, SN_license, FASTA, PROP_DIA ?: "", "pulsarStep3", pulsar3_input)
	} else {
		pulsarStep3_output = PULSAR_3_LIB(Spectronaut, SN_license, FASTA, PROP_DIA ?: "", "pulsarStep3", pulsar3_input)
	}

	kit_file = COMBINE_PSAR(Spectronaut, SN_license, FASTA, pulsarStep3_output.collect(), EXT_PSAR ?: "", PROP_DIA ?: "")

	kit_file.view { "KIT OUTPUT: $it" }

	kit_file_value = kit_file.first()
	
	rawfiles_for_dia = Channel.fromPath("${params.rawfile_dir}/*.{d,raw,RAW,wiff,mzML}", type: 'any', checkIfExists: true, glob: true)
		.ifEmpty { error "Cannot find any rawfiles in ${params.rawfile_dir}" }

	// Check if excludePattern is defined and filter rawfiles accordingly
	if (params.excludePattern) {
		log.info "Exclude pattern defined: '${params.excludePattern}'"
		filtered_rawfiles = rawfiles_for_dia
			.filter { rawfile -> !rawfile.name.contains(params.excludePattern) }
			.ifEmpty { error "All rawfiles in ${params.rawfile_dir} were excluded by excludePattern '${params.excludePattern}'." }
	} else {
		log.info "Exclude pattern not defined. Considering all rawfiles."
		filtered_rawfiles = rawfiles_for_dia
	}


	if (batchSize > 1) {
		batchSize_dia = batchSize * 2
		rawfile_batches_dia = filtered_rawfiles
			.buffer(size: batchSize_dia, remainder: true)

		rawfile_batches_dia.view { batch -> "DIA BATCH (${batch.size()} files): ${batch}" }

		log.info "Processing raw files in batches of ${batchSize_dia}"

		dia_output = WORKFLOW_DIA_BATCH(Spectronaut, SN_license, FASTA, kit_file_value, rawfile_batches_dia, EXT_PSAR ?: "", PROP_DIA ?: "", RANDOM_SLEEP)

	} else {
		log.info "Processing raw files individually (batch size = 1)"
		filtered_rawfiles.subscribe { println "Processing Mapped rawfile: $it for DIA search" }
		dia_output = WORKFLOW_DIA(Spectronaut, SN_license, FASTA, kit_file_value, filtered_rawfiles, EXT_PSAR ?: "", PROP_DIA ?: "", RANDOM_SLEEP)
	}
	
	
	dia_output.view { "DIA Output: $it" }
	
	merged_input = dia_output.collect()

	def rawDir = new File(params.rawfile_dir).getAbsoluteFile()
	def validExtensions = ['.raw', '.RAW', '.wiff', '.mzML']
	def fileCount = rawDir.listFiles()?.count { f ->
		(f.isFile() && validExtensions.any { f.name.endsWith(it) }) ||
		(f.isDirectory() && f.name.endsWith('.d'))
	} ?: 0
	
	println "Number of raw files: $fileCount"

	def inputNormSne  = resolveOptionalPathInput(params.INPUT_NORM_SNE, 'INPUT_NORM_SNE')
	def sampleLinking = resolveOptionalPathInput(params.SAMPLE_LINKING, 'SAMPLE_LINKING')

	if ((inputNormSne || sampleLinking) && fileCount > params.max_files_for_ManageSNE) {
		log.warn "INPUT_NORM_SNE / SAMPLE_LINKING are only supported by manageSNE (not combine). Increase max_files_for_ManageSNE or run '-entry MANAGE_SNE'."
	}

	if (fileCount > params.max_files_for_ManageSNE && REPORT_FLAGS) {
		log.info "INFO: SNE files will be subjected to CombineSNE with Report schema input as there are more than ${params.max_files_for_ManageSNE} raw files"
		COMBINE_SNE_REPORT(Spectronaut, SN_license, FASTA, merged_input, PROP_DIA, REPORT_FLAGS)
	} else if (fileCount > params.max_files_for_ManageSNE) {
		log.info "INFO: SNE files will be subjected to CombineSNE as there are more than ${params.max_files_for_ManageSNE} raw files"
		COMBINE_SNE(Spectronaut, SN_license, FASTA, merged_input, PROP_DIA)
	
        } else {
		log.info "INFO: Executing ManageSNE to merge all SNEs to a single SNE file"
		MERGE_SNE(Spectronaut, SN_license, merged_input, PROP_DIA ?: "", REPORT_FLAGS, COND_SETUP ?: "", inputNormSne, sampleLinking, params.dia_output)
	}
}

// ============================================================
// Standalone manageSNE execution:
//   Apply PROP_DIA (-s), COND_SETUP (-con), INPUT_NORM_SNE (--inputNormalizationSNE),
//   and/or SAMPLE_LINKING (--sampleLinking) to an existing .sne file, save the new .sne,
//   and export any *.rs report schemas found in ./rs/.
//   nextflow run main.nf -entry MANAGE_SNE -params-file params.yaml --sne path/to/file.sne
// ============================================================
workflow MANAGE_SNE {

	def spec_bin = resolveSpecBin()
	def license  = resolveLicense()

	[params.log_dir, params.tmp_dir, params.manage_sne_output].each { dirPath ->
		def d = new File(dirPath.toString())
		if (!d.exists() && !d.mkdirs()) {
			error "Could not create directory: ${dirPath}"
		}
	}

	def snePath       = resolveSneFile()
	def rsInfo        = discoverReportFiles()
	if (rsInfo.files) {
		log.info "Using report schema(s) from ${rsInfo.dir}: ${rsInfo.files}"
	} else {
		log.info "No .rs report schema files found in ${rsInfo.dir}; using default Spectronaut report settings."
	}

	def PROP_DIA      = (params.PROP_DIA && !params.PROP_DIA.contains("null")) ? resolveFilePath(params.PROP_DIA) : ""
	def COND_SETUP    = (params.COND_SETUP && !params.COND_SETUP.contains("null")) ? resolveFilePath(params.COND_SETUP) : ""
	def inputNormSne  = resolveOptionalPathInput(params.INPUT_NORM_SNE, 'INPUT_NORM_SNE')
	def sampleLinking = resolveOptionalPathInput(params.SAMPLE_LINKING, 'SAMPLE_LINKING')

	log.info "Running manageSNE on .sne file: ${snePath}"
	def Spectronaut = Channel.value(spec_bin)
	def SN_license  = Channel.value(license)
	def sne_ch      = Channel.fromPath(snePath, checkIfExists: true)
	def rs_ch       = rsInfo.files ? Channel.value(rsInfo.files.collect { file(it) }) : []

	MANAGE_SNE_PROCESS(Spectronaut, SN_license, sne_ch, PROP_DIA, rs_ch, COND_SETUP, inputNormSne, sampleLinking, params.manage_sne_output)
}

// ============================================================
// Standalone report generation (separate from manageSNE post-processing):
//   Export report(s) from an existing .sne file using all *.rs schemas in ./rs/.
//   nextflow run main.nf -entry REPORT -params-file params.yaml --sne path/to/file.sne
// ============================================================
workflow REPORT {

	def spec_bin = resolveSpecBin()
	def license  = resolveLicense()

	[params.log_dir, params.tmp_dir, params.report_output].each { dirPath ->
		def d = new File(dirPath.toString())
		if (!d.exists() && !d.mkdirs()) {
			error "Could not create directory: ${dirPath}"
		}
	}

	def snePath = resolveSneFile()
	def rsInfo  = discoverReportFiles()
	if (!rsInfo.files) {
		error "ERROR: No .rs report schema files found in ${rsInfo.dir}. Place one or more .rs files in '${rsInfo.dir}'."
	}

	log.info "Exporting report(s) from ${snePath} using schemas in ${rsInfo.dir}: ${rsInfo.files}"
	def Spectronaut = Channel.value(spec_bin)
	def SN_license  = Channel.value(license)
	def sne_ch      = Channel.fromPath(snePath, checkIfExists: true)
	def rs_ch       = Channel.value(rsInfo.files.collect { file(it) })

	EXPORT_REPORT(Spectronaut, SN_license, sne_ch, rs_ch, params.report_output)
}

