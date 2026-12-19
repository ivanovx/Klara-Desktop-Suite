# The look of Qt programs, for each Qt whose development files are here
# (qt6-base-dev, qtbase5-dev). The folder must be called "styles": Qt looks
# for it in QT_PLUGIN_PATH.
foreach v : ['6', '5']
  qt = import('qt' + v)
  dep = dependency('qt' + v, modules: ['Core', 'Gui', 'Widgets'], required: false)
  # Not qt.has_tools(): that wants lrelease too, which is in another package.
  if dep.found()
    shared_module('klarastyle' + v,
      'klarastyle.cpp',
      qt.compile_moc(sources: 'klarastyle.cpp', include_directories: include_directories('.'), dependencies: dep),
      dependencies: dep,
      cpp_args: ['-DQT_PLUGIN'],
      override_options: ['cpp_std=' + (v == '6' ? 'c++17' : 'c++11')],
    )
  endif
endforeach
