find_program(KEYCAP_ODIN NAMES odin REQUIRED NO_CMAKE_FIND_ROOT_PATH)
set(keycap_dir "${CMAKE_CURRENT_BINARY_DIR}/generated/keycaps")
set(keycap_tool "${CMAKE_CURRENT_BINARY_DIR}/generated/keycaps_tool")
add_custom_command(
  OUTPUT "${keycap_tool}"
  COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/generated"
  COMMAND "${KEYCAP_ODIN}" build "${HALO3_PORT}/tools/keycaps" -o:speed "-out:${keycap_tool}"
  DEPENDS "${HALO3_PORT}/tools/keycaps/main.odin"
  COMMENT "Building Odin keycap generator"
  VERBATIM)
add_custom_command(
  OUTPUT "${keycap_dir}/keycaps.inc" "${keycap_dir}/keycaps.bin"
  COMMAND "${keycap_tool}" --font "${HALO3_PORT}/data/fonts/halo3_body.otf" pack "${keycap_dir}"
  DEPENDS "${keycap_tool}" "${HALO3_PORT}/data/fonts/halo3_body.otf"
  COMMENT "Generating keyboard and mouse prompt glyphs"
  VERBATIM)
set_source_files_properties("${HALO3_PORT}/sdk/input/keycap.c" PROPERTIES
  COMPILE_OPTIONS -std=c23
  INCLUDE_DIRECTORIES "${keycap_dir}"
  OBJECT_DEPENDS "${keycap_dir}/keycaps.inc;${keycap_dir}/keycaps.bin")
