################################################################################
## Project configurations                                                     ##
################################################################################

# Needs Erlang/OTP 28 or later. TypEr and Dialyzer come with OTP.
#
#   make              build ebin/
#   make test         the EUnit tests in test/
#   make plt          a PLT for Dialyzer and TypEr, in _build/interfacer.plt
#   make examples     check the examples with Interfacer, if src/interfacer is there
#   make diff         what the examples change in the OTP sources
#   make LOG=1 ...    compile the logging macros of include/log.hrl in, if it is there

BIN=ebin
INCLUDE=include
SRC=src
TEST=test
BUILD=_build
EXAMPLES=$(SRC)/examples
CMD=./src/interfacer
PLT=$(BUILD)/interfacer.plt

ifdef LOG
  FLAGS=+debug_info -Dlog
else
  FLAGS=+debug_info
endif

define recursive
	$(shell find $(1) -name "*.$(2)")
endef

all: compile

# The backend behaviour first, if it is there. The examples are left out:
# upstream/ holds OTP's init and beam_lib.
compile: clean
	mkdir -p $(BIN)
	$(if $(wildcard $(SRC)/interfacer_backend.erl),erlc -pa $(BIN) $(FLAGS) -I $(INCLUDE) -o $(BIN) $(SRC)/interfacer_backend.erl)
	erlc -pa $(BIN) $(FLAGS) -I $(INCLUDE) -o $(BIN) \
	  $(filter-out $(SRC)/interfacer_backend.erl $(EXAMPLES)/%,$(call recursive,$(SRC),erl))
	$(if $(wildcard $(SRC)/interfacer.app.src),cp $(SRC)/interfacer.app.src $(BIN)/interfacer.app)

compile-test: compile
	erlc -DTEST -pa $(BIN) $(FLAGS) -I $(INCLUDE) -o $(BIN) $(wildcard $(TEST)/*.erl)

test: compile-test
	erl -noshell -pa $(BIN) -eval \
	  'Tests = [list_to_atom(filename:basename(F, ".erl")) || F <- filelib:wildcard("$(TEST)/*_tests.erl")], case eunit:test(Tests, [verbose]) of ok -> halt(0); _ -> halt(1) end'

$(PLT):
	mkdir -p $(BUILD)
	dialyzer --build_plt --output_plt $@ --apps erts kernel stdlib compiler || [ $$? -eq 2 ]

plt: $(PLT)

ifneq ($(wildcard $(CMD)),)
examples: compile $(PLT)
	$(CMD) --backend dialyzer --plt $(PLT) $(EXAMPLES)/otp/*.erl $(EXAMPLES)/*/otp/*.erl $(EXAMPLES)/*/plain/*.erl
else
examples:
	@echo "make examples needs $(CMD), which is not in this tree"
endif

diff:
	@diff -u $(EXAMPLES)/otp/upstream/init.erl $(EXAMPLES)/otp/init_example.erl || [ $$? -eq 1 ]
	@diff -u $(EXAMPLES)/otp/upstream/beam_lib.erl $(EXAMPLES)/otp/beam_lib_example.erl || [ $$? -eq 1 ]

# Keeps the PLT, which takes a minute to build; distclean removes it too.
clean:
	rm -rf $(BIN) erl_crash.dump

distclean: clean
	rm -rf $(BUILD)

.PHONY: all compile compile-test test plt examples diff clean distclean
