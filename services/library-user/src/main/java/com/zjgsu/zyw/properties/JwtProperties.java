package com.zjgsu.zyw.properties;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

@Component
@ConfigurationProperties(prefix = "zyw.jwt")
@Data
public class JwtProperties {

    private String secret;

    /** 有效期（分钟），未配置时默认 120，避免 Long 拆箱 NPE */
    private Long expireMinutes = 120L;

}
