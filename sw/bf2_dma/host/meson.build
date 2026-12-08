
project('DOCA_SAMPLE', 'C', 'CPP',
	# Get version number from file.
	version: run_command(find_program('cat'),
		files('/opt/mellanox/doca/applications/VERSION'), check: true).stdout().strip(),
	license: 'Proprietary',
	default_options: ['buildtype=debug'],
	meson_version: '>= 0.61.2'
)

SAMPLE_NAME = 'ssd_host'

# Comment this line to restore warnings of experimental DOCA features
add_project_arguments('-D DOCA_ALLOW_EXPERIMENTAL_API', language: ['c', 'cpp'])

sample_dependencies = []
# Required for all DOCA programs
sample_dependencies += dependency('doca-common')
# The DOCA library of the sample itself
sample_dependencies += dependency('doca-dma')
# Utility DOCA library for executables
sample_dependencies += dependency('doca-argp')
# Add NUMA support
sample_dependencies += dependency('numa')

sdksamples_srcs = [
	'../common/dma_common.c',
    '../common/ssd_socket.c',
	# Common code for all DOCA samples
	'/opt/mellanox/doca/samples/common.c',
	# Common code for all DOCA applications
	'/opt/mellanox/doca/applications/common/utils.c',
]

sample_inc_dirs  = []
# Common DOCA library logic
# Common SSD logic
sample_inc_dirs += include_directories('../common')
# Common DOCA logic (samples)
sample_inc_dirs += include_directories('/opt/mellanox/doca/samples/')
# Common DOCA logic
sample_inc_dirs += include_directories('/opt/mellanox/doca/')
# Common DOCA logic (applications)
sample_inc_dirs += include_directories('/opt/mellanox/doca/applications/common')

executable('doca_' + SAMPLE_NAME, [SAMPLE_NAME + '.c'] + sdksamples_srcs,
	c_args : '-Wno-missing-braces',
	dependencies : sample_dependencies,
	include_directories: sample_inc_dirs,
	install: false)
