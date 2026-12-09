find_package(Threads REQUIRED)

# Builds the dlopened test module `target` from `source`. Modules whose entry points are found by
# path keep CMake's "lib" prefix only when LIB_PREFIX is given.
function(vespera_fixture target source)
  cmake_parse_arguments(PARSE_ARGV 2 fixture "LIB_PREFIX" "" "DEFINITIONS")
  add_library(${target} MODULE ${source})
  target_include_directories(${target} PRIVATE ${PROJECT_SOURCE_DIR}/include)
  target_compile_definitions(${target} PRIVATE ${fixture_DEFINITIONS})
  set_target_properties(${target} PROPERTIES C_VISIBILITY_PRESET hidden CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON)
  if(NOT fixture_LIB_PREFIX)
    set_target_properties(${target} PROPERTIES PREFIX "")
  endif()
  vespera_warnings(${target})
endfunction()

# Adds test `name` running `target` with the built FIXTURES' paths as its arguments, in order.
function(vespera_fixture_test name target)
  cmake_parse_arguments(PARSE_ARGV 2 test "" "" "FIXTURES")
  set(files "")
  foreach(fixture IN LISTS test_FIXTURES)
    list(APPEND files $<TARGET_FILE:${fixture}>)
  endforeach()
  if(test_FIXTURES)
    add_dependencies(${target} ${test_FIXTURES})
  endif()
  add_test(NAME ${name} COMMAND ${target} ${files})
endfunction()

# Bridge tests compile the bridge with the session against the fake audio engine.
set(app_audio_sources ${PROJECT_SOURCE_DIR}/src/app_audio.cpp
  ${PROJECT_SOURCE_DIR}/src/audio_session.cpp ${PROJECT_SOURCE_DIR}/src/offline_render.cpp
  ${PROJECT_SOURCE_DIR}/src/reamp_job.cpp)

# Adds the audio bridge test `name`, built as vespera_<name>_test from `source`.
function(vespera_bridge_test name source)
  cmake_parse_arguments(PARSE_ARGV 2 bridge "" "" "FIXTURES")
  set(target vespera_${name}_test)
  add_executable(${target} ${source} fake_audio_engine.cpp ${app_audio_sources})
  target_include_directories(${target} PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}
    $<TARGET_PROPERTY:audio_engine,INTERFACE_INCLUDE_DIRECTORIES>)
  target_link_libraries(${target} PRIVATE vespera_runtime vespera_core_io
    nlohmann_json::nlohmann_json Threads::Threads ${CMAKE_DL_LIBS})
  if(APPLE)
    target_link_libraries(${target} PRIVATE "-framework CoreMIDI" "-framework CoreFoundation")
  endif()
  vespera_warnings(${target})
  vespera_fixture_test(${name} ${target} FIXTURES ${bridge_FIXTURES})
endfunction()

vespera_fixture(vespera_fixture_gain fixtures/gain_module.cpp)
vespera_fixture(vespera_fixture_tempo fixtures/tempo_module.cpp LIB_PREFIX)
vespera_fixture(vespera_fixture_pedal fixtures/pedal_module.cpp LIB_PREFIX)
vespera_fixture(vespera_fixture_pedal_offset_bypass fixtures/pedal_module.cpp LIB_PREFIX
  DEFINITIONS "PEDAL_ID=\"test.pedal.offset-bypass\"" PEDAL_BYPASS_PARAMETER=3)
set(special_fixtures "")
foreach(name a b c)
  vespera_fixture(vespera_fixture_special_${name} fixtures/pedal_module.cpp LIB_PREFIX
    DEFINITIONS "PEDAL_ID=\"test.special.${name}\"")
  list(APPEND special_fixtures vespera_fixture_special_${name})
endforeach()
foreach(index RANGE 8)
  vespera_fixture(vespera_fixture_midi_special_${index} fixtures/midi_module.cpp LIB_PREFIX
    DEFINITIONS "MIDI_ID=\"test.midi.special.${index}\"")
  list(APPEND special_fixtures vespera_fixture_midi_special_${index})
endforeach()
vespera_fixture(vespera_fixture_delay fixtures/delay_module.cpp)
vespera_fixture(vespera_fixture_delay_unbounded fixtures/delay_module.cpp
  DEFINITIONS "DELAY_ID=\"test.delay.unbounded\"" DELAY_TAIL=UINT64_MAX)
vespera_fixture(vespera_fixture_echo fixtures/echo_module.cpp)
foreach(fixture probe no_entry state)
  vespera_fixture(vespera_fixture_${fixture} fixtures/${fixture}_module.c)
endforeach()
vespera_fixture(vespera_fixture_opaque_state fixtures/opaque_state_module.cpp)

set(shared_fixtures "")
function(vespera_shared_fixture name)
  vespera_fixture(vespera_fixture_shared_${name} fixtures/shared_module.cpp
    DEFINITIONS "SHARED_ID=\"test.shared.${name}\"" ${ARGN})
  set(shared_fixtures ${shared_fixtures} vespera_fixture_shared_${name} PARENT_SCOPE)
endfunction()
vespera_shared_fixture(a SHARED_STAGE=1)
vespera_shared_fixture(b SHARED_STAGE=2)
vespera_shared_fixture(c SHARED_STAGE=3 SHARED_MODEL=1)
vespera_shared_fixture(d SHARED_STAGE=4 SHARED_MODEL=2)
vespera_shared_fixture(e SHARED_STAGE=5 SHARED_MODEL=1)
vespera_shared_fixture(lead SHARED_STAGE=6 SHARED_LEADING=1 SHARED_MIDI=1)
vespera_shared_fixture(late SHARED_STAGE=7)
vespera_shared_fixture(twin SHARED_STAGE=8 SHARED_SECTION=2)
vespera_shared_fixture(other SHARED_STAGE=9 "SHARED_ENGINE=\"test.other/1\"")
vespera_shared_fixture(renamed SHARED_STAGE=10 "SHARED_ENABLE_PREFIX=\"Part \"")
vespera_shared_fixture(bad SHARED_STAGE=11 SHARED_BAD_ROLE=1)
vespera_shared_fixture(retain SHARED_STAGE=13 SHARED_SECTION=11 SHARED_RETAINS=1)
vespera_shared_fixture(tempo SHARED_STAGE=14 SHARED_SECTION=10 SHARED_TEMPO=1)
vespera_shared_fixture(work SHARED_STAGE=0 SHARED_SECTION=4 SHARED_SERVICES=1)

function(vespera_branch_fixture name)
  vespera_fixture(vespera_fixture_branch_${name} fixtures/branch_module.cpp
    DEFINITIONS "BRANCH_ID=\"test.branch.${name}\"" ${ARGN})
endfunction()
vespera_branch_fixture(plain)
vespera_branch_fixture(no_values BRANCH_VALUES=0)
vespera_branch_fixture(no_bypass BRANCH_BYPASS=0)
vespera_branch_fixture(midi BRANCH_MIDI=1)
vespera_branch_fixture(stepped BRANCH_STEPPED_MIX=1)

# Audio bridge Special FX routes: route selector fixtures.
function(vespera_route_fixture name)
  vespera_fixture(vespera_fixture_route_${name} fixtures/route_module.cpp
    DEFINITIONS "ROUTE_ID=\"test.route.${name}\"" ${ARGN})
endfunction()
vespera_route_fixture(a)
vespera_route_fixture(b)
vespera_route_fixture(three ROUTE_COUNT=3)
vespera_route_fixture(slow ROUTE_LATENCY_1=24)
vespera_route_fixture(failing ROUTE_FAILS=1)

# Native branch absorption uses only synthetic shared engines.
function(vespera_native_branch_fixture name section)
  vespera_fixture(vespera_fixture_native_branch_${name} fixtures/native_branch_module.cpp
    DEFINITIONS "NATIVE_ID=\"test.native.${name}\"" NATIVE_SECTION=${section} ${ARGN})
endfunction()
vespera_native_branch_fixture(main 0)
vespera_native_branch_fixture(branch 1)
vespera_native_branch_fixture(post 2)
vespera_native_branch_fixture(extra 3)
vespera_native_branch_fixture(older 1 NATIVE_OLDER)

if(APPLE)
  add_executable(vespera_audio_unit_sdk_test audio_unit_sdk_test.cpp)
  target_link_libraries(vespera_audio_unit_sdk_test PRIVATE vespera_runtime
    "-framework AudioToolbox" "-framework CoreFoundation")
  vespera_warnings(vespera_audio_unit_sdk_test)
  add_test(NAME audio_unit_sdk COMMAND vespera_audio_unit_sdk_test)
endif()

add_executable(vespera_tempo_test tempo_test.cpp)
target_link_libraries(vespera_tempo_test PRIVATE vespera_runtime)
vespera_warnings(vespera_tempo_test)
add_test(NAME tempo COMMAND vespera_tempo_test)

add_executable(vespera_offline_render_test offline_render_test.cpp fake_audio_engine.cpp
  ${PROJECT_SOURCE_DIR}/src/audio_session.cpp ${PROJECT_SOURCE_DIR}/src/offline_render.cpp)
target_include_directories(vespera_offline_render_test PRIVATE ${PROJECT_SOURCE_DIR}/src
  $<TARGET_PROPERTY:audio_engine,INTERFACE_INCLUDE_DIRECTORIES>)
target_link_libraries(vespera_offline_render_test PRIVATE vespera_runtime vespera_core_io)
vespera_warnings(vespera_offline_render_test)
vespera_fixture_test(offline_render vespera_offline_render_test FIXTURES vespera_fixture_gain
  vespera_fixture_delay vespera_fixture_delay_unbounded vespera_fixture_echo)

add_executable(vespera_core_io_test core_io_test.cpp support/allocation_counter.cpp)
target_link_libraries(vespera_core_io_test PRIVATE vespera_core_io)
vespera_warnings(vespera_core_io_test)
add_test(NAME core_io COMMAND vespera_core_io_test)

add_executable(vespera_audio_fuzz_test audio_fuzz_test.cpp)
target_link_libraries(vespera_audio_fuzz_test PRIVATE vespera_runtime)
vespera_warnings(vespera_audio_fuzz_test)
vespera_fixture_test(synthetic_audio vespera_audio_fuzz_test FIXTURES vespera_fixture_gain)

add_executable(vespera_runtime_test runtime_test.cpp support/allocation_counter.cpp)
target_link_libraries(vespera_runtime_test PRIVATE vespera_runtime Threads::Threads ${CMAKE_DL_LIBS})
vespera_warnings(vespera_runtime_test)
vespera_fixture_test(runtime vespera_runtime_test FIXTURES vespera_fixture_gain vespera_fixture_probe
  vespera_fixture_no_entry)

add_executable(vespera_shared_test shared_test.cpp)
target_link_libraries(vespera_shared_test PRIVATE vespera_runtime ${CMAKE_DL_LIBS})
vespera_warnings(vespera_shared_test)
vespera_fixture_test(shared_engine vespera_shared_test FIXTURES ${shared_fixtures})

vespera_bridge_test(app_audio app_audio_test.cpp FIXTURES vespera_fixture_gain vespera_fixture_pedal
  vespera_fixture_tempo vespera_fixture_shared_a vespera_fixture_shared_b
  vespera_fixture_pedal_offset_bypass vespera_fixture_shared_lead ${special_fixtures})

vespera_bridge_test(app_audio_wire app_audio_wire_test.cpp)
target_compile_definitions(vespera_app_audio_wire_test PRIVATE
  VESPERA_BRIDGE_FIXTURES="${PROJECT_SOURCE_DIR}/apps/macos/Tests/Fixtures/bridge")
vespera_bridge_test(app_audio_reamp app_audio_reamp_test.cpp FIXTURES vespera_fixture_gain)
set_tests_properties(app_audio_reamp PROPERTIES TIMEOUT 120)

vespera_bridge_test(app_audio_state app_audio_state_test.cpp FIXTURES vespera_fixture_opaque_state)

add_executable(vespera_state_test state_test.cpp)
target_link_libraries(vespera_state_test PRIVATE vespera_runtime ${CMAKE_DL_LIBS})
vespera_warnings(vespera_state_test)
vespera_fixture_test(state vespera_state_test FIXTURES vespera_fixture_gain vespera_fixture_state
  vespera_fixture_probe)

add_executable(vespera_audio_session_test audio_session_test.cpp fake_audio_engine.cpp
  support/allocation_counter.cpp ${PROJECT_SOURCE_DIR}/src/audio_session.cpp)
target_include_directories(vespera_audio_session_test PRIVATE
  $<TARGET_PROPERTY:audio_engine,INTERFACE_INCLUDE_DIRECTORIES>)
target_link_libraries(vespera_audio_session_test PRIVATE vespera_runtime vespera_core_io)
vespera_warnings(vespera_audio_session_test)
vespera_fixture_test(audio_session vespera_audio_session_test FIXTURES vespera_fixture_gain)
set_tests_properties(audio_session PROPERTIES ENVIRONMENT "ASAN_OPTIONS=detect_leaks=0")

add_executable(vespera_live_graph_test live_graph_test.cpp fake_audio_engine.cpp
  support/allocation_counter.cpp ${PROJECT_SOURCE_DIR}/src/audio_session.cpp)
target_include_directories(vespera_live_graph_test PRIVATE
  $<TARGET_PROPERTY:audio_engine,INTERFACE_INCLUDE_DIRECTORIES>)
target_link_libraries(vespera_live_graph_test PRIVATE vespera_runtime vespera_core_io ${CMAKE_DL_LIBS})
vespera_warnings(vespera_live_graph_test)
vespera_fixture_test(live_graph vespera_live_graph_test FIXTURES vespera_fixture_gain
  vespera_fixture_probe)
set_tests_properties(live_graph PROPERTIES ENVIRONMENT "ASAN_OPTIONS=detect_leaks=0")

add_executable(vespera_audio_engine_integration_test audio_engine_integration_test.cpp
  scripted_audio_backend.cpp pinned_audio_engine.cpp ${PROJECT_SOURCE_DIR}/src/audio_session.cpp)
target_include_directories(vespera_audio_engine_integration_test PRIVATE
  ${audio_io_core_SOURCE_DIR}/include ${audio_io_core_SOURCE_DIR}/src)
target_link_libraries(vespera_audio_engine_integration_test PRIVATE vespera_runtime vespera_core_io
  Threads::Threads ${CMAKE_DL_LIBS})
vespera_warnings(vespera_audio_engine_integration_test)
vespera_fixture_test(audio_engine_integration vespera_audio_engine_integration_test
  FIXTURES vespera_fixture_probe vespera_fixture_gain)

add_executable(vespera_parameter_queue_test parameter_queue_test.cpp
  support/allocation_counter.cpp)
target_link_libraries(vespera_parameter_queue_test PRIVATE vespera_runtime Threads::Threads)
vespera_warnings(vespera_parameter_queue_test)
add_test(NAME parameter_queue COMMAND vespera_parameter_queue_test)

add_executable(vespera_core_io_session_test core_io_session_test.cpp scripted_audio_backend.cpp
  pinned_audio_engine.cpp ${PROJECT_SOURCE_DIR}/src/audio_session.cpp)
target_include_directories(vespera_core_io_session_test PRIVATE
  ${audio_io_core_SOURCE_DIR}/include ${audio_io_core_SOURCE_DIR}/src)
target_link_libraries(vespera_core_io_session_test PRIVATE vespera_runtime vespera_core_io
  Threads::Threads ${CMAKE_DL_LIBS})
vespera_warnings(vespera_core_io_session_test)
vespera_fixture_test(core_io_session vespera_core_io_session_test FIXTURES vespera_fixture_gain)

add_executable(vespera_kit_test kit_test.cpp)
target_include_directories(vespera_kit_test PRIVATE ${PROJECT_SOURCE_DIR}/include)
vespera_warnings(vespera_kit_test)
add_test(NAME kit COMMAND vespera_kit_test)

add_executable(vespera_graph_branch_test graph_branch_test.cpp support/allocation_counter.cpp)
target_link_libraries(vespera_graph_branch_test PRIVATE vespera_runtime ${CMAKE_DL_LIBS})
vespera_warnings(vespera_graph_branch_test)
vespera_fixture_test(graph_branch vespera_graph_branch_test FIXTURES vespera_fixture_branch_plain
  vespera_fixture_branch_no_values vespera_fixture_branch_no_bypass vespera_fixture_shared_a
  vespera_fixture_shared_b vespera_fixture_shared_c vespera_fixture_shared_retain
  vespera_fixture_branch_midi vespera_fixture_branch_stepped)

vespera_bridge_test(app_audio_route app_audio_route_test.cpp FIXTURES vespera_fixture_gain
  vespera_fixture_pedal vespera_fixture_shared_a vespera_fixture_route_a vespera_fixture_route_b
  vespera_fixture_route_three vespera_fixture_route_slow vespera_fixture_route_failing)

add_executable(vespera_native_branch_test native_branch_test.cpp support/allocation_counter.cpp)
target_link_libraries(vespera_native_branch_test PRIVATE vespera_runtime ${CMAKE_DL_LIBS})
vespera_warnings(vespera_native_branch_test)
vespera_fixture_test(native_branch vespera_native_branch_test FIXTURES
  vespera_fixture_native_branch_main vespera_fixture_native_branch_branch
  vespera_fixture_native_branch_post vespera_fixture_native_branch_extra
  vespera_fixture_native_branch_older)

vespera_bridge_test(app_audio_native_branch app_audio_native_branch_test.cpp FIXTURES
  vespera_fixture_native_branch_main vespera_fixture_native_branch_branch
  vespera_fixture_native_branch_post vespera_fixture_midi_special_0)
set_tests_properties(app_audio_native_branch PROPERTIES TIMEOUT 30)

vespera_bridge_test(take_reamp_parity take_reamp_parity_test.cpp FIXTURES vespera_fixture_gain
  vespera_fixture_delay vespera_fixture_tempo)
set_tests_properties(take_reamp_parity PROPERTIES TIMEOUT 300)

add_executable(vespera_tuner_tap_test tuner_tap_test.cpp fake_audio_engine.cpp
  support/allocation_counter.cpp ${PROJECT_SOURCE_DIR}/src/audio_session.cpp)
target_include_directories(vespera_tuner_tap_test PRIVATE ${PROJECT_SOURCE_DIR}/src
  $<TARGET_PROPERTY:audio_engine,INTERFACE_INCLUDE_DIRECTORIES>)
target_link_libraries(vespera_tuner_tap_test PRIVATE vespera_runtime vespera_core_io)
vespera_warnings(vespera_tuner_tap_test)
add_test(NAME tuner_tap COMMAND vespera_tuner_tap_test)

vespera_bridge_test(app_audio_tuner app_audio_tuner_test.cpp)

vespera_fixture(vespera_fixture_timing fixtures/timing_module.cpp)
vespera_bridge_test(app_audio_crossfade app_audio_crossfade_test.cpp FIXTURES vespera_fixture_gain
  vespera_fixture_probe vespera_fixture_timing vespera_fixture_midi_special_0)
set_tests_properties(app_audio_crossfade PROPERTIES TIMEOUT 120)

# Executables that compile the audio session directly also need its take recorder.
get_property(session_targets DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR} PROPERTY BUILDSYSTEM_TARGETS)
foreach(target IN LISTS session_targets)
  get_property(sources TARGET ${target} PROPERTY SOURCES)
  if(sources MATCHES "src/audio_session\\.cpp")
    target_link_libraries(${target} PRIVATE vespera_take)
  endif()
endforeach()

if(VESPERA_SANITIZERS)
  # Dlopened fixture modules stand in for external plugins, which are never built with this
  # tree's sanitizers. AddressSanitizer on macOS mis-flags in-bounds reads of globals in
  # dlopened instrumented images once dlclose and a later dlopen reuse their mapping, so the
  # fixtures opt out while every test executable keeps full instrumentation.
  get_property(fixtures DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR} PROPERTY BUILDSYSTEM_TARGETS)
  foreach(fixture IN LISTS fixtures)
    get_property(kind TARGET ${fixture} PROPERTY TYPE)
    if(kind STREQUAL "MODULE_LIBRARY")
      target_compile_options(${fixture} PRIVATE -fno-sanitize=address,undefined)
      target_link_options(${fixture} PRIVATE -fno-sanitize=address,undefined)
    endif()
  endforeach()
endif()

if(APPLE)
  add_executable(vespera_audio_unit_preparation_test audio_unit_preparation_test.cpp
    fake_audio_unit.cpp)
  target_include_directories(vespera_audio_unit_preparation_test PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR})
  target_link_libraries(vespera_audio_unit_preparation_test PRIVATE vespera_runtime
    Threads::Threads "-framework AudioToolbox" "-framework CoreFoundation")
  vespera_warnings(vespera_audio_unit_preparation_test)
  add_test(NAME audio_unit_preparation COMMAND vespera_audio_unit_preparation_test)
  set_tests_properties(audio_unit_preparation PROPERTIES TIMEOUT 60)
endif()
