SF      ?= ../cache/softfloat
SFLIB   ?= $(SF)/build/Linux-x86_64-GCC/softfloat.a
CXXFLAGS = -std=c++17 -O2 -g -Wall -Wextra -Wno-unused-parameter -I$(SF)/source/include
r3kiss: main.cpp r3k_iss.cpp r3k_iss.h sysbus.h
	$(CXX) $(CXXFLAGS) -o $@ main.cpp r3k_iss.cpp $(SFLIB)
clean:
	rm -f r3kiss
