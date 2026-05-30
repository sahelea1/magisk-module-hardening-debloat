VERSION := $(shell awk -F= '/^version=/{print $$2}' module/module.prop)
ZIP     := riti-harden-$(VERSION).zip

.PHONY: zip clean

zip:
	@rm -f $(ZIP)
	@cd module && zip -r9 ../$(ZIP) . \
		-x '*.DS_Store' '*/.git*' '*/__pycache__/*'
	@printf "\nbuilt %s (%s bytes)\n" $(ZIP) "$$(stat -c %s $(ZIP) 2>/dev/null || stat -f %z $(ZIP))"

clean:
	@rm -f riti-harden-*.zip
