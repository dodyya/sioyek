# From a completed qmake shadow build, run
# make -f ../sioyek/tests/regression.mk check-book
TESTS := $(dir $(abspath $(firstword $(MAKEFILE_LIST))))
include Makefile
regression.o: $(TESTS)regression.cpp Makefile
	$(CXX) -c $(CXXFLAGS) $(INCPATH) -o $@ $<
regression-main.o: $(TESTS)../pdf_viewer/main.cpp main.o
	$(CXX) -c $(CXXFLAGS) $(INCPATH) -Dmain=sioyek_entry -o $@ $<
regression: regression.o regression-main.o $(filter-out main.o,$(OBJECTS))
	$(CXX) $(LFLAGS) -o $@ $^ $(LIBS)
.PHONY: check-book
check-book: regression
	QT_QPA_PLATFORM=offscreen ./regression
