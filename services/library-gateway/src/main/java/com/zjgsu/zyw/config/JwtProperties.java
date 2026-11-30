package com.zjgsu.zyw.config;

import lombok.Data;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.core.io.Resource;
import org.springframework.stereotype.Component;

import java.time.Duration;

@Data
@Component
@ConfigurationProperties(prefix = "zyw.jwt")
public class JwtProperties {
    private String secret;

    /** 有效期（分钟），未配置时默认 120，避免 Long 拆箱 NPE */
    private Long expireMinutes = 120L;
}
