package dot

import "testing"

func TestParseDevicesFlatArray(t *testing.T) {
	raw := []byte(`[{"id":"ABCD1234EFGH","edition":2,"model":"quote_0","series":"quote"}]`)
	devices, err := parseDevices(raw)
	if err != nil {
		t.Fatalf("解析失败: %v", err)
	}
	if len(devices) != 1 || devices[0].ID != "ABCD1234EFGH" || devices[0].Model != "quote_0" {
		t.Fatalf("设备字段错误: %+v", devices)
	}
}

func TestParseDevicesEnvelope(t *testing.T) {
	raw := []byte(`{"data":[{"deviceId":"AAA","alias":"书桌","model":"quote_0"}]}`)
	devices, err := parseDevices(raw)
	if err != nil || len(devices) != 1 || devices[0].Alias != "书桌" {
		t.Fatalf("envelope 解析失败: %+v %v", devices, err)
	}
}

func TestParseDevicesEmpty(t *testing.T) {
	devices, err := parseDevices([]byte(`[]`))
	if err != nil || len(devices) != 0 {
		t.Fatalf("空列表应正常返回: %v %v", devices, err)
	}
}
